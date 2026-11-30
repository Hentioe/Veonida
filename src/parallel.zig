const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Blake3 = std.crypto.hash.Blake3;
const Manifest = @import("Manifest.zig");

pub const Error = Allocator.Error || error{
    /// 工作线程数无效。
    InvalidWorkers,
    /// 并行操作已取消。
    OperationCancelled,
    /// 工作线程创建失败。
    UnableToSpawnWorkers,
    /// 扫描条目类型无效。
    InvalidScanEntry,
    /// 文件已在读取过程中变化。
    FileChanged,
    /// 文件统计失败。
    UnableToStat,
    /// 文件读取失败。
    UnableToRead,
};

/// 每个任务保存独立的目录句柄、规范化相对路径和可选的期望摘要。
pub const Task = struct {
    root_dir: Io.Dir,
    relative: []const u8,
    /// 验证器提供期望摘要；扫描器的任务保持 null，继续只负责生成文件条目。
    expected_hash: ?[32]u8 = null,

    pub fn deinit(self: Task, allocator: Allocator) void {
        allocator.free(self.relative);
    }
};

/// 每个槽位只保存对应任务的文件条目、并行错误和摘要差异标记。
pub const Slot = struct {
    file: ?Manifest.FileEntry = null,
    err: ?Error = null,
    /// 摘要不一致是致命验证差异；工作线程发现后会取消其他尚未领取的任务。
    hash_mismatch: bool = false,
};

/// 进度回调只接收已经归一化到 [0, 100] 的百分比，不暴露内部任务计数。
pub const ProgressCallback = *const fn (*anyopaque, u8) void;

/// 并行任务的进度通知：先知道扫描总数，开始时为 0%，每完成一个文件就更新一次。
/// 百分比使用公式：已完成文件数 × 100 ÷ 总文件数。
pub const Progress = struct {
    callback: ProgressCallback,
    context: *anyopaque,
};

/// 可由调用线程外部设置的协作取消标志；工作线程只在安全读取边界停止。
/// 验证器和扫描器共用这一类型，调用方无需依赖内部线程池实现。
pub const Cancellation = struct {
    cancelled: std.atomic.Value(bool) = .init(false),

    /// 发布取消标志；已在读取中的线程会在下一个 64 KiB 缓冲区边界退出。
    pub fn cancel(self: *Cancellation) void {
        self.cancelled.store(true, .release);
    }

    /// 使用 acquire/load 配对读取取消标志，确保看到外部线程发布的最新状态。
    pub fn isCancelled(self: *const Cancellation) bool {
        return self.cancelled.load(.acquire);
    }

    /// 开始新任务前清除上一次取消状态，复用同一取消对象不会遗留停止请求。
    pub fn reset(self: *Cancellation) void {
        self.cancelled.store(false, .release);
    }
};

pub const Context = struct {
    allocator: Allocator,
    io: Io,
    tasks: []const Task,
    slots: []Slot,
    cursor: std.atomic.Value(usize) = .init(0),
    completed: std.atomic.Value(usize) = .init(0),
    progress: ?Progress = null,
    /// 原子标志供固定工作线程和外部调用方协作退出；线程不会被强制杀死。
    /// 读取每个 64 KiB 块后检查一次，避免取消后继续哈希剩余内容。
    cancelled: *Cancellation,

    /// 设置取消标志后，尚未开始读取或尚未领取任务的线程会停止，不强制终止线程。
    pub fn cancel(self: *Context) void {
        self.cancelled.cancel();
    }

    /// 使用 acquire/load 配对读取取消标志，确保线程看到其他线程发布的致命状态。
    pub fn isCancelled(self: *const Context) bool {
        return self.cancelled.isCancelled();
    }
};

/// 固定线程池通过原子游标领取任务，线程数由调用方参数决定。
pub fn run(
    allocator: Allocator,
    io: Io,
    tasks: []const Task,
    slots: []Slot,
    workers: usize,
    cancellation: ?*Cancellation,
    progress: ?Progress,
) Error!void {
    // 0 工作线程不能消费任务；必须在分配线程切片前拒绝该参数。
    if (workers == 0) return error.InvalidWorkers;

    // 调用方未提供取消对象时创建内部对象；内部致命错误仍可复用同一退出机制。
    var own_cancellation = Cancellation{};
    const cancellation_state = cancellation orelse &own_cancellation;
    if (cancellation_state.isCancelled()) return error.OperationCancelled;

    // 所有线程共享同一个游标、取消标志和槽位数组，任务只按原子游标领取。
    var context = Context{
        .allocator = allocator,
        .io = io,
        .tasks = tasks,
        .slots = slots,
        .progress = progress,
        .cancelled = cancellation_state,
    };

    // 已知任务总数后，任务池开始前报告 0%；每个任务完成时重新计算已完成与总数的百分比。
    if (context.progress) |progress_handler| {
        progress_handler.callback(progress_handler.context, 0);
    }

    // 固定线程切片只受调用方指定的 workers 限制，不使用任务总数推导线程数。
    var threads: []std.Thread = try allocator.alloc(std.Thread, workers);
    defer allocator.free(threads);

    // 记录实际成功创建的线程数，使创建失败时只 join 已成功启动的线程。
    var spawned: usize = 0;
    errdefer {
        for (threads[0..spawned]) |thread| thread.join();
    }

    // 固定循环创建并启动 workers 个工作线程，不为每个文件创建线程。
    while (spawned < workers) : (spawned += 1) {
        threads[spawned] = std.Thread.spawn(.{}, worker, .{&context}) catch {
            return error.UnableToSpawnWorkers;
        };
    }

    // 等待固定线程池内所有已创建线程退出，取消只协作停止读取，不强制终止线程。
    for (threads[0..spawned]) |thread| thread.join();
}

/// 摘要差异或 I/O 错误会设置取消标志，防止其他线程继续领取任务。
fn worker(context: *Context) void {
    while (!context.isCancelled()) {
        // fetchAdd 为每个线程原子分配下一个任务索引，越界表示任务队列已耗尽。
        const index = context.cursor.fetchAdd(1, .monotonic);
        if (index >= context.tasks.len) return;

        const task = context.tasks[index];
        const slot: Slot = hashFile(context, task) catch |err| block: {
            // I/O、统计或读取错误是致命并行错误，发布停止标志避免继续领取任务。
            context.cancel();
            break :block .{ .err = err };
        };
        // 槽位索引由任务索引决定，合并阶段可以按确定顺序读取，不依赖线程完成顺序。
        context.slots[index] = slot;

        // 任务完成后通知调用方；线程池内部用原子计数保证回调进度不会倒退。
        const completed = context.completed.fetchAdd(1, .monotonic) + 1;
        if (context.progress) |progress| {
            const percent = if (context.tasks.len == 0)
                @as(u8, 100)
            else
                @as(u8, @intCast((completed * 100) / context.tasks.len));
            progress.callback(progress.context, @min(percent, 100));
        }

        if (slot.hash_mismatch) {
            // 哈希差异与 I/O 错误一样致命，但需要槽位保留路径对应关系供验证器汇总报告。
            context.cancel();
        }
    }
}

/// 先统计再打开文件，读取后再次确认大小和类型，以拒绝哈希期间发生的并发变化。
fn hashFile(
    context: *Context,
    task: Task,
) Error!Slot {
    const io = context.io;
    const before = task.root_dir.statFile(io, task.relative, .{ .follow_symlinks = false }) catch {
        return error.UnableToStat;
    };
    // 并行任务只处理普通文件；目录、链接或特殊类型不得进入文件读取逻辑。
    if (before.kind != .file) return error.InvalidScanEntry;

    // 禁止跟随符号链接，确保任务在读取前后仍操作原始普通文件条目。
    var file = task.root_dir.openFile(io, task.relative, .{
        .mode = .read_only,
        .follow_symlinks = false,
    }) catch return error.UnableToRead;
    defer file.close(io);

    std.log.info("Scanning: {s}", .{task.relative});
    const digest = try readHash(context, io, file, before.size);

    // 哈希读取后再次复查文件状态，拒绝读取过程中被替换或截断的文件。
    const after = file.stat(io) catch return error.UnableToStat;
    // 大小或类型变化意味着摘要不再对应稳定文件，必须视为并发变化而非摘要差异。
    if (after.size != before.size or after.kind != .file) return error.FileChanged;

    // 验证任务携带期望摘要；扫描任务为空，不做比较并继续生成条目。
    if (task.expected_hash) |expected| {
        if (!std.mem.eql(u8, &digest, &expected)) return .{ .hash_mismatch = true };
    }

    return try buildFileSlot(context.allocator, task.relative, before.size, digest);
}

/// 每读取一个固定缓冲区检查取消标志；读取字数异常时视为并发变化。
fn readHash(
    context: *Context,
    io: Io,
    file: Io.File,
    expected_size: u64,
) Error![32]u8 {
    var hasher = Blake3.init(.{});
    // 固定 64 KiB 缓冲区限制每次读取内存占用，不随文件或条目数量增长。
    var buffer: [64 * 1024]u8 = undefined;
    var read_total: u64 = 0;

    while (true) {
        const read_count = file.readPositional(io, &.{buffer[0..]}, read_total) catch {
            return error.UnableToRead;
        };
        // 0 表示读到 EOF；在此前累计的字节数必须与期望大小完全一致。
        if (read_count == 0) break;

        // 累计真实读取字节数用于发现读取截断、扩展或并发替换。
        read_total += read_count;
        if (context.isCancelled()) return error.OperationCancelled;
        hasher.update(buffer[0..read_count]);
    }

    // 实际读取长度与统计大小不一致时，不能接受该摘要作为稳定文件结果。
    if (read_total != expected_size) return error.FileChanged;
    // BLAKE3 固定产生 32 字节摘要，再由调用方统一转换为带算法前缀的文本。
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    return digest;
}

/// 分配失败会通过 errdefer 释放已成功分配的路径、摘要和类型文本。
fn buildFileSlot(
    allocator: Allocator,
    relative: []const u8,
    size: u64,
    digest: [32]u8,
) Error!Slot {
    const path = try allocator.dupe(u8, relative);
    errdefer allocator.free(path);

    // 清单统一使用小写十六进制，避免平台或调用方输入大小写影响确定性内容。
    const hex = std.fmt.bytesToHex(digest, .lower);
    const hash = try allocator.alloc(u8, 75);
    errdefer allocator.free(hash);
    // 算法前缀和 64 个十六进制字符组成清单规定的 75 字节摘要文本。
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
