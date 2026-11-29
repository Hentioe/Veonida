const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const relative_path = @import("relative_path.zig");
const manifest_api = @import("manifest.zig");
const scanner_parallel = @import("scanner_parallel.zig");
const scanner_glob = @import("scanner_glob.zig");
const scanner_format = @import("scanner_format.zig");

pub const ScanError = scanner_parallel.ParallelError || Allocator.Error || error{
    /// 扫描过程中发现无法接受的文件类型或无法建立安全相对路径。
    InvalidScanEntry,
    /// 文件在统计和读取之间发生变化，或读取字节数与预期大小不一致。
    FileChanged,
    /// 目录条目重复，说明扫描数据中出现了平台路径冲突。
    DuplicateEntry,
    /// 游戏根目录无法打开，不能继续扫描。
    UnableToOpenRoot,
    /// 遍历目录或读取目录项失败。
    UnableToTraverse,
    /// 读取文件统计信息失败。
    UnableToStat,
    /// 打开或读取文件失败。
    UnableToRead,
    /// 清单中的排除 glob 无法由现有库解析。
    InvalidExclude,
    /// 扫描完成后无法分配叶子或计算根哈希。
    RootHashUnavailable,
    /// 并行工作线程数必须至少为 1。
    InvalidWorkers,
    /// 固定工作线程池无法创建。
    UnableToSpawnWorkers,
};

/// 并行设置；默认只使用一个工作线程，保持顺序扫描兼容性和确定性。
pub const ScanOptions = struct {
    workers: usize = 1,
};

/// 顺序扫描的结果只包含普通文件和普通目录；符号链接不会作为条目返回。
pub const Result = struct {
    files: std.ArrayList(manifest_api.FileEntry),
    symlinks: std.ArrayList(manifest_api.SymlinkEntry),
    dirs: std.ArrayList([]const u8),
    root_hash: ?[]u8,

    pub fn deinit(self: *Result, allocator: Allocator) void {
        if (self.root_hash) |root_hash| allocator.free(root_hash);
        for (self.files.items) |file| {
            allocator.free(file.path);
            allocator.free(file.type);
            allocator.free(file.hash);
        }
        self.files.deinit(allocator);
        for (self.symlinks.items) |symlink| {
            allocator.free(symlink.path);
            allocator.free(symlink.target);
        }
        self.symlinks.deinit(allocator);
        for (self.dirs.items) |dir| allocator.free(dir);
        self.dirs.deinit(allocator);
    }
};

/// 从指定游戏目录遍历条目，并按可配置工作线程数并行计算普通文件摘要。
/// workers 为 0 时立即返回错误，避免配置错误被悄悄降级为无并行语义。
pub fn scan(allocator: Allocator, io: Io, root_path: []const u8, excludes: []const []const u8, options: ScanOptions) ScanError!Result {
    if (options.workers == 0) return error.InvalidWorkers;
    var root = Io.Dir.cwd().openDir(io, root_path, .{
        .iterate = true,
        .follow_symlinks = false,
    }) catch return error.UnableToOpenRoot;
    defer root.close(io);

    var result = Result{
        .files = .empty,
        .symlinks = .empty,
        .dirs = .empty,
        .root_hash = null,
    };
    errdefer result.deinit(allocator);

    var tasks: std.ArrayList(scanner_parallel.Task) = .empty;
    errdefer deinitTasks(allocator, &tasks);

    var walker = try root.walk(allocator);
    defer walker.deinit();

    while (walker.next(io) catch return error.UnableToTraverse) |entry| {
        const relative = relative_path.normalizeRelative(allocator, entry.path) catch {
            return error.InvalidScanEntry;
        };
        if (try scanner_glob.isExcluded(relative, excludes)) {
            allocator.free(relative);
            continue;
        }

        switch (entry.kind) {
            .directory => try appendDir(allocator, &result, relative, &tasks),
            .file => try appendTask(allocator, root, relative, &tasks, &result),
            .sym_link => try appendSymlink(allocator, io, entry.dir, entry.basename, relative, &result, &tasks),
            else => {
                allocator.free(relative);
                return error.InvalidScanEntry;
            },
        }
    }

    const worker_count = @min(options.workers, tasks.items.len);
    if (worker_count > 0) {
        const slots = try allocator.alloc(scanner_parallel.Slot, tasks.items.len);
        defer allocator.free(slots);
        @memset(slots, .{});

        try scanner_parallel.run(allocator, io, tasks.items, slots, worker_count);

        // 所有槽位先检查错误，再开始合并，避免部分成功条目混入失败扫描结果。
        for (slots) |slot| {
            if (slot.err) |err| {
                freeSlots(allocator, slots);
                switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.InvalidWorkers => return error.InvalidWorkers,
                    error.UnableToSpawnWorkers => return error.UnableToSpawnWorkers,
                    error.InvalidScanEntry => return error.InvalidScanEntry,
                    error.FileChanged => return error.FileChanged,
                    error.UnableToStat => return error.UnableToStat,
                    error.UnableToRead => return error.UnableToRead,
                    else => return error.InvalidScanEntry,
                }
            }
        }

        for (slots) |slot| {
            if (slot.file) |file| try result.files.append(allocator, file);
        }
    }

    deinitTasks(allocator, &tasks);

    scanner_format.sortFiles(&result.files);
    scanner_format.sortSymlinks(&result.symlinks);
    scanner_format.sortDirs(&result.dirs);
    result.root_hash = scanner_format.calculateRootHash(allocator, result.files.items) catch {
        return error.RootHashUnavailable;
    };
    return result;
}

fn appendDir(
    allocator: Allocator,
    result: *Result,
    relative: []const u8,
    tasks: *std.ArrayList(scanner_parallel.Task),
) !void {
    for (result.dirs.items) |dir| {
        if (std.mem.eql(u8, dir, relative)) {
            allocator.free(relative);
            return error.DuplicateEntry;
        }
    }
    for (result.symlinks.items) |symlink| {
        if (std.mem.eql(u8, symlink.path, relative)) {
            allocator.free(relative);
            return error.DuplicateEntry;
        }
    }
    for (tasks.items) |task| {
        if (std.mem.eql(u8, task.relative, relative)) {
            allocator.free(relative);
            return error.DuplicateEntry;
        }
    }
    try result.dirs.append(allocator, relative);
}

fn appendSymlink(
    allocator: Allocator,
    io: Io,
    containing_dir: Io.Dir,
    basename: [:0]const u8,
    relative: []const u8,
    result: *Result,
    tasks: *std.ArrayList(scanner_parallel.Task),
) !void {
    var target_buffer: [4096]u8 = undefined;
    const target_length = containing_dir.readLink(io, basename, &target_buffer) catch {
        allocator.free(relative);
        return error.UnableToRead;
    };

    const target = try allocator.dupe(u8, target_buffer[0..target_length]);
    errdefer allocator.free(target);
    for (target) |*byte| {
        if (byte.* == '\\') byte.* = '/';
    }

    // 链接路径不得与普通文件或另一个链接复用同一规范化路径。
    for (tasks.items) |task| {
        if (std.mem.eql(u8, task.relative, relative)) {
            allocator.free(relative);
            allocator.free(target);
            return error.DuplicateEntry;
        }
    }
    for (result.dirs.items) |dir| {
        if (std.mem.eql(u8, dir, relative)) {
            allocator.free(relative);
            allocator.free(target);
            return error.DuplicateEntry;
        }
    }
    for (result.symlinks.items) |symlink| {
        if (std.mem.eql(u8, symlink.path, relative)) {
            allocator.free(relative);
            allocator.free(target);
            return error.DuplicateEntry;
        }
    }

    try result.symlinks.append(allocator, .{
        .path = relative,
        .target = target,
    });
}

fn appendTask(
    allocator: Allocator,
    root_dir: Io.Dir,
    relative: []const u8,
    tasks: *std.ArrayList(scanner_parallel.Task),
    result: *Result,
) !void {
    for (result.dirs.items) |dir| {
        if (std.mem.eql(u8, dir, relative)) {
            allocator.free(relative);
            return error.DuplicateEntry;
        }
    }
    for (result.symlinks.items) |symlink| {
        if (std.mem.eql(u8, symlink.path, relative)) {
            allocator.free(relative);
            return error.DuplicateEntry;
        }
    }
    for (tasks.items) |task| {
        if (std.mem.eql(u8, task.relative, relative)) {
            allocator.free(relative);
            return error.DuplicateEntry;
        }
    }

    try tasks.append(allocator, .{
        .root_dir = root_dir,
        .relative = relative,
    });
}

fn deinitTasks(allocator: Allocator, tasks: *std.ArrayList(scanner_parallel.Task)) void {
    for (tasks.items) |task| {
        allocator.free(task.relative);
    }
    tasks.deinit(allocator);
}

fn freeSlots(allocator: Allocator, slots: []scanner_parallel.Slot) void {
    for (slots) |slot| {
        if (slot.file) |file| {
            allocator.free(file.path);
            allocator.free(file.type);
            allocator.free(file.hash);
        }
    }
}
