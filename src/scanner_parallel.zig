const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Blake3 = std.crypto.hash.Blake3;
const manifest = @import("manifest.zig");

pub const ParallelError = error{
    /// 工作线程数量必须至少为 1；该错误由扫描入口校验配置，不由工作线程池内部触发。
    InvalidWorkers,
    /// 分配线程句柄数组成功后，创建一个或多个系统工作线程失败。
    UnableToSpawnWorkers,
    /// 遍历发现的条目不是普通文件，或文件类型在统计和读取期间发生了不允许的变化。
    InvalidScanEntry,
    /// 文件读取期间发生大小变化、实际读取长度异常，或读取前后类型不再一致。
    FileChanged,
    /// 调用文件系统统计接口失败，无法确认读取前或读取后的文件状态。
    UnableToStat,
    /// 打开、读取或关闭文件所需的文件操作失败。
    UnableToRead,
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
};

/// 固定数量的工作线程通过原子游标领取任务，任务数固定且不会为每个文件创建线程。
pub fn run(
    allocator: Allocator,
    io: Io,
    tasks: []const Task,
    slots: []Slot,
    workers: usize,
) (ParallelError || Allocator.Error)!void {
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
    while (true) {
        const index = context.cursor.fetchAdd(1, .monotonic);
        if (index >= context.tasks.len) return;

        const task = context.tasks[index];
        context.slots[index] = hashFile(context.allocator, context.io, task) catch |err| .{
            .err = err,
        };
    }
}

fn hashFile(
    allocator: Allocator,
    io: Io,
    task: Task,
) (ParallelError || Allocator.Error)!Slot {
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

    var hasher = Blake3.init(.{});
    var buffer: [64 * 1024]u8 = undefined;
    var read_total: u64 = 0;

    while (true) {
        const read_count = file.readPositional(io, &.{buffer[0..]}, read_total) catch {
            return error.UnableToRead;
        };
        if (read_count == 0) break;
        read_total += read_count;
        hasher.update(buffer[0..read_count]);
    }

    if (read_total != before.size) return error.FileChanged;

    const after = file.stat(io) catch return error.UnableToStat;
    if (after.size != before.size or after.kind != .file) return error.FileChanged;

    const path = try allocator.dupe(u8, task.relative);
    errdefer allocator.free(path);

    var hash_bytes: [32]u8 = undefined;
    hasher.final(&hash_bytes);
    const hex = std.fmt.bytesToHex(hash_bytes, .lower);

    const hash = try allocator.alloc(u8, 75);
    errdefer allocator.free(hash);
    @memcpy(hash[0..11], "blake3-256:");
    @memcpy(hash[11..], &hex);

    const type_text = try allocator.dupe(u8, "file");
    errdefer allocator.free(type_text);

    return .{ .file = .{
        .path = path,
        .size = before.size,
        .type = type_text,
        .hash = hash,
    } };
}
