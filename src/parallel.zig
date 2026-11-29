const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Blake3 = std.crypto.hash.Blake3;
const manifest = @import("manifest.zig");

pub const Error = Allocator.Error || error{
    InvalidWorkers, // 无效工作线程数。
    OperationCancelled, // 并行操作已取消。
    UnableToSpawnWorkers, // 工作线程创建失败。
    InvalidScanEntry, // 扫描条目无效。
    FileChanged, // 文件已变化。
    UnableToStat, // 文件无法统计。
    UnableToRead, // 文件无法读取。
};

/// 每个文件任务保存独立的目录句柄、保留副本的 basename 和规范化相对路径。
/// 工作线程只读取任务，不修改共享清单数组，因此并行度不会改变最终排序结果。
pub const Task = struct {
    root_dir: Io.Dir,
    relative: []const u8,

    pub fn deinit(self: Task, allocator: Allocator) void {
        allocator.free(self.relative);
    }
};

/// 工作线程独立写入槽位；合并阶段会检查每个槽位并按任务顺序统一生成清单。
pub const Slot = struct {
    file: ?manifest.FileEntry = null,
    err: ?anyerror = null,
};

pub const Context = struct {
    allocator: Allocator,
    io: Io,
    tasks: []const Task,
    slots: []Slot,
    cursor: std.atomic.Value(usize) = .init(0),
    /// 原子标志供固定工作线程协作退出；线程不会被强制杀死。
    /// 读取每个 64 KiB 块后检查一次，避免取消后继续哈希剩余内容。
    cancelled: std.atomic.Value(bool) = .init(false),

    pub fn cancel(self: *Context) void {
        self.cancelled.store(true, .release);
    }

    pub fn isCancelled(self: *const Context) bool {
        return self.cancelled.load(.acquire);
    }
};

/// 固定数量的工作线程通过原子游标领取任务，任务数固定且不会为每个文件创建线程。
pub fn run(
    allocator: Allocator,
    io: Io,
    tasks: []const Task,
    slots: []Slot,
    workers: usize,
) Error!void {
    var context = Context{
        .allocator = allocator,
        .io = io,
        .tasks = tasks,
        .slots = slots,
    };

    var threads: []std.Thread = try allocator.alloc(std.Thread, workers);
    defer allocator.free(threads);

    var spawned: usize = 0;
    errdefer {
        for (threads[0..spawned]) |thread| thread.join();
    }

    while (spawned < workers) : (spawned += 1) {
        threads[spawned] = std.Thread.spawn(.{}, worker, .{&context}) catch {
            return error.UnableToSpawnWorkers;
        };
    }

    for (threads[0..spawned]) |thread| thread.join();
}

fn worker(context: *Context) void {
    while (!context.isCancelled()) {
        const index = context.cursor.fetchAdd(1, .monotonic);
        if (index >= context.tasks.len) return;

        const task = context.tasks[index];
        context.slots[index] = hashFile(context, task) catch |err| block: {
            // 致命错误发布停止标志，尚未开始的任务无需继续领取。
            context.cancel();
            break :block .{ .err = err };
        };
    }
}

fn hashFile(
    context: *Context,
    task: Task,
) Error!Slot {
    const io = context.io;
    const before = task.root_dir.statFile(io, task.relative, .{ .follow_symlinks = false }) catch {
        return error.UnableToStat;
    };
    if (before.kind != .file) return error.InvalidScanEntry;

    var file = task.root_dir.openFile(io, task.relative, .{
        .mode = .read_only,
        .follow_symlinks = false,
    }) catch return error.UnableToRead;
    defer file.close(io);

    std.log.info("Scanning: {s}", .{task.relative});
    const digest = try readHash(context, io, file, before.size);

    const after = file.stat(io) catch return error.UnableToStat;
    if (after.size != before.size or after.kind != .file) return error.FileChanged;

    return try buildFileSlot(context.allocator, task.relative, before.size, digest);
}

/// 每读取一个 64 KiB 块检查一次取消标志，再更新 BLAKE3 缓冲区。
/// 返回后由 hashFile 的 defer 关闭文件，读取过程中分配的资源只有栈缓冲区。
fn readHash(
    context: *Context,
    io: Io,
    file: Io.File,
    expected_size: u64,
) Error![32]u8 {
    var hasher = Blake3.init(.{});
    var buffer: [64 * 1024]u8 = undefined;
    var read_total: u64 = 0;

    while (true) {
        const read_count = file.readPositional(io, &.{buffer[0..]}, read_total) catch {
            return error.UnableToRead;
        };
        if (read_count == 0) break;

        read_total += read_count;
        if (context.isCancelled()) return error.OperationCancelled;
        hasher.update(buffer[0..read_count]);
    }

    if (read_total != expected_size) return error.FileChanged;
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    return digest;
}

/// 将原始摘要和路径转换为槽位条目；任何分配失败都会释放此前已成功分配的资源。
fn buildFileSlot(
    allocator: Allocator,
    relative: []const u8,
    size: u64,
    digest: [32]u8,
) Error!Slot {
    const path = try allocator.dupe(u8, relative);
    errdefer allocator.free(path);

    const hex = std.fmt.bytesToHex(digest, .lower);
    const hash = try allocator.alloc(u8, 75);
    errdefer allocator.free(hash);
    @memcpy(hash[0..11], "blake3-256:");
    @memcpy(hash[11..], &hex);

    const type_text = try allocator.dupe(u8, "file");
    errdefer allocator.free(type_text);

    return .{ .file = .{
        .path = path,
        .size = size,
        .type = type_text,
        .hash = hash,
    } };
}
