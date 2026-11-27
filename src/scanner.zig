const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Blake3 = std.crypto.hash.Blake3;
const libglob = @import("libglob");
const relative_path = @import("relative_path.zig");
const manifest_api = @import("manifest.zig");
const merkle_root = @import("merkle_root.zig");

pub const ScanError = error{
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
};

/// 顺序扫描的结果只包含普通文件和普通目录；符号链接不会作为条目返回。
pub const Result = struct {
    files: std.ArrayList(manifest_api.FileEntry),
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
        for (self.dirs.items) |dir| allocator.free(dir);
        self.dirs.deinit(allocator);
    }
};

/// 从指定游戏目录顺序遍历条目，并使用清单提供的 glob 排除规则过滤结果。
/// 此阶段刻意不使用工作线程池，后续并行版本仍可复用同一套条目规范化和排除逻辑。
pub fn scan(allocator: Allocator, io: Io, root_path: []const u8, excludes: []const []const u8) (ScanError || Allocator.Error)!Result {
    var root = Io.Dir.cwd().openDir(io, root_path, .{
        .iterate = true,
        .follow_symlinks = false,
    }) catch return error.UnableToOpenRoot;
    defer root.close(io);

    var result = Result{
        .files = .empty,
        .dirs = .empty,
        .root_hash = null,
    };
    errdefer result.deinit(allocator);

    var walker = try root.walk(allocator);
    defer walker.deinit();

    while (walker.next(io) catch return error.UnableToTraverse) |entry| {
        const relative = relative_path.normalizeRelative(allocator, entry.path) catch {
            return error.InvalidScanEntry;
        };
        errdefer allocator.free(relative);

        if (try isExcluded(relative, excludes)) {
            allocator.free(relative);
            continue;
        }

        switch (entry.kind) {
            .directory => try appendDir(allocator, &result, relative),
            .file => try appendFile(allocator, io, entry.dir, entry.basename, relative, &result),
            .sym_link => allocator.free(relative),
            else => {
                allocator.free(relative);
                return error.InvalidScanEntry;
            },
        }
    }

    sortFiles(&result.files);
    sortDirs(&result.dirs);
    result.root_hash = calculateRootHash(allocator, result.files.items) catch {
        return error.RootHashUnavailable;
    };
    return result;
}

fn isExcluded(relative: []const u8, excludes: []const []const u8) ScanError!bool {
    for (excludes) |pattern| {
        // 无斜杠的模式约定匹配任意目录层级中的文件名；有斜杠的模式匹配规范化相对路径。
        if (std.mem.indexOfScalar(u8, pattern, '/') == null) {
            const basename = std.fs.path.basename(relative);
            if (libglob.match(pattern, basename, .{}) catch return error.InvalidExclude) return true;
        }

        if (libglob.match(pattern, relative, .{ .pathname = true }) catch return error.InvalidExclude) return true;

        // saves/** 的语义同时包含目录自身；这比只匹配 saves/ 下的子条目更符合排除目录规则。
        if (std.mem.endsWith(u8, pattern, "/**")) {
            const prefix = pattern[0 .. pattern.len - 3];
            if (std.mem.eql(u8, relative, prefix) or
                (relative.len > prefix.len and
                    std.mem.startsWith(u8, relative, prefix) and relative[prefix.len] == '/'))
            {
                return true;
            }
        }
    }
    return false;
}

fn appendDir(allocator: Allocator, result: *Result, relative: []const u8) !void {
    for (result.dirs.items) |dir| {
        if (std.mem.eql(u8, dir, relative)) {
            allocator.free(relative);
            return error.DuplicateEntry;
        }
    }
    try result.dirs.append(allocator, relative);
}

fn appendFile(
    allocator: Allocator,
    io: Io,
    containing_dir: Io.Dir,
    basename: [:0]const u8,
    relative: []const u8,
    result: *Result,
) !void {
    const before = containing_dir.statFile(io, basename, .{ .follow_symlinks = false }) catch {
        return error.UnableToStat;
    };
    if (before.kind != .file) {
        allocator.free(relative);
        return error.InvalidScanEntry;
    }

    var file = containing_dir.openFile(io, basename, .{
        .mode = .read_only,
        .follow_symlinks = false,
    }) catch return error.UnableToRead;
    defer file.close(io);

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

    if (read_total != before.size) {
        allocator.free(relative);
        return error.FileChanged;
    }

    const after = file.stat(io) catch return error.UnableToStat;
    if (after.size != before.size or after.kind != .file) {
        allocator.free(relative);
        return error.FileChanged;
    }

    var hash_bytes: [32]u8 = undefined;
    hasher.final(&hash_bytes);
    const hex = std.fmt.bytesToHex(hash_bytes, .lower);

    const hash = try allocator.alloc(u8, 75);
    errdefer allocator.free(hash);
    @memcpy(hash[0..11], "blake3-256:");
    @memcpy(hash[11..], &hex);

    const type_text = try allocator.dupe(u8, "file");
    errdefer allocator.free(type_text);

    try result.files.append(allocator, .{
        .path = relative,
        .size = before.size,
        .type = type_text,
        .hash = hash,
    });
}

fn sortFiles(files: *std.ArrayList(manifest_api.FileEntry)) void {
    std.mem.sort(manifest_api.FileEntry, files.items, {}, compareFiles);
}

fn compareFiles(_: void, left: manifest_api.FileEntry, right: manifest_api.FileEntry) bool {
    return std.mem.lessThan(u8, left.path, right.path);
}

fn calculateRootHash(allocator: Allocator, files: []const manifest_api.FileEntry) ![]u8 {
    const leaves = try allocator.alloc(merkle_root.Leaf, files.len);
    defer allocator.free(leaves);

    for (files, 0..) |file, index| {
        var hash: [32]u8 = undefined;
        const decoded = try std.fmt.hexToBytes(&hash, file.hash[11..]);
        leaves[index] = .{ .path = file.path, .size = file.size, .hash = hash };
        if (decoded.len != hash.len) return error.OutOfMemory;
    }

    return try merkle_root.calculate(allocator, leaves);
}

fn sortDirs(dirs: *std.ArrayList([]const u8)) void {
    std.mem.sort([]const u8, dirs.items, {}, compareDirs);
}

fn compareDirs(_: void, left: []const u8, right: []const u8) bool {
    return std.mem.lessThan(u8, left, right);
}

test "scan fixture with exclusions and symlinks" {
    const io = std.testing.io;
    const excludes = [_][]const u8{ "*.log", "saves/**" };

    var result = try scan(std.testing.allocator, io, "tests/fixtures/game", &excludes);
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 5), result.files.items.len);
    try std.testing.expectEqual(@as(usize, 4), result.dirs.items.len);

    try std.testing.expectEqualStrings("Game.exe", result.files.items[0].path);
    try std.testing.expectEqual(@as(u64, 32), result.files.items[0].size);
    try std.testing.expectEqualStrings("blake3-256:", result.files.items[0].hash[0..11]);

    for (result.files.items) |file| {
        try std.testing.expect(!std.mem.endsWith(u8, file.path, ".log"));
        try std.testing.expect(!std.mem.startsWith(u8, file.path, "saves/"));
        try std.testing.expect(std.mem.indexOf(u8, file.path, "link") == null);
    }

    for (result.dirs.items) |dir| {
        try std.testing.expect(!std.mem.eql(u8, dir, "saves"));
        try std.testing.expect(std.mem.indexOf(u8, dir, "link") == null);
    }

    try std.testing.expect(result.root_hash != null);
    const root_hash = result.root_hash.?;
    const manifest = manifest_api.Manifest{
        .format = manifest_api.format_version,
        .game = "GTA",
        .version = "1",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .exclude = &.{ "*.log", "saves/**" },
        .files = result.files.items,
        .dirs = result.dirs.items,
    };

    try manifest_api.validateRootHash(std.testing.allocator, manifest);
}
