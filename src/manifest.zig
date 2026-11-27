const std = @import("std");
const Allocator = std.mem.Allocator;
const path_module = @import("path.zig");
const root_hash_module = @import("root_hash.zig");

pub const format_version = 1;

pub const ValidationError = error{
    /// 清单格式版本不是当前支持的固定版本。
    UnsupportedFormat,
    /// 根哈希或文件摘要不是有效的 blake3-256 十六进制文本。
    InvalidDigest,
    /// 文件条目不是普通文件类型 file。
    InvalidFileType,
    /// 文件或目录路径不安全或无法规范化。
    InvalidPath,
    /// 文件或目录条目重复。
    DuplicatePath,
    /// 文件或目录条目未按规范化路径升序排列。
    PathsNotSorted,
    /// exclude 数组包含无效 glob、绝对路径或父目录规则。
    InvalidExclude,
    /// 声明的根哈希与文件条目重建的 Merkle 根哈希不一致。
    RootHashMismatch,
    /// 根哈希校验所需分配或计算无法完成。
    RootHashCheckUnavailable,
};

/// 单个文件清单条目。字符串哈希字段保留 JSON 文本表示，比较时统一解析算法前缀。
pub const FileEntry = struct {
    path: []const u8,
    size: u64,
    type: []const u8,
    hash: []const u8,
};

/// 内置清单的顶层结构；数组的所有权由 std.json.Parsed 管理。
/// 调用方应在校验完成后才使用 parsed.value，因为校验同时检查格式安全边界。
pub const Manifest = struct {
    format: u32,
    game: []const u8,
    version: []const u8,
    platform: []const u8,
    root_hash: []const u8,
    exclude: []const []const u8,
    files: []const FileEntry,
    dirs: []const []const u8,
};

/// 从 JSON 文本解析清单并立即校验格式和安全路径约束。
/// 返回 Parsed 可用于取出 value，并通过 deinit 一次释放解析器产生的全部分配。
pub fn parse(allocator: Allocator, json: []const u8) !std.json.Parsed(Manifest) {
    var parsed = try std.json.parseFromSlice(Manifest, allocator, json, .{});

    validate(allocator, parsed.value) catch |err| {
        parsed.deinit();
        return err;
    };

    return parsed;
}

pub fn validate(allocator: Allocator, manifest: Manifest) ValidationError!void {
    if (manifest.format != format_version) return error.UnsupportedFormat;
    try validateDigest(manifest.root_hash);

    var file_index: usize = 0;
    while (file_index < manifest.files.len) : (file_index += 1) {
        const file = manifest.files[file_index];
        try validateManifestPath(file.path);
        if (!std.mem.eql(u8, file.type, "file")) return error.InvalidFileType;
        try validateDigest(file.hash);

        if (file_index > 0) {
            try validateOrderedUnique(file.path, manifest.files[file_index - 1].path);
        }
    }

    var dir_index: usize = 0;
    while (dir_index < manifest.dirs.len) : (dir_index += 1) {
        try validateManifestPath(manifest.dirs[dir_index]);
        if (dir_index > 0) {
            try validateOrderedUnique(manifest.dirs[dir_index], manifest.dirs[dir_index - 1]);
        }
    }

    try validateExclude(manifest.exclude);
    try validateRootHash(allocator, manifest);
}

/// 将清单中的文件条目重建为根哈希叶子，重新计算 Merkle 根并与声明值逐字节比较。
/// 十六进制允许大小写混用，但比较不区分大小写，避免合法格式被平台或作者习惯影响。
pub fn validateRootHash(allocator: Allocator, manifest: Manifest) ValidationError!void {
    const leaves = allocator.alloc(root_hash_module.Leaf, manifest.files.len) catch {
        return error.RootHashCheckUnavailable;
    };
    defer allocator.free(leaves);

    for (manifest.files, 0..) |file, index| {
        var hash: [32]u8 = undefined;
        const decoded = std.fmt.hexToBytes(&hash, file.hash[11..]) catch {
            return error.InvalidDigest;
        };
        if (decoded.len != hash.len) return error.InvalidDigest;

        leaves[index] = .{
            .path = file.path,
            .size = file.size,
            .hash = hash,
        };
    }

    const calculated = root_hash_module.calculate(allocator, leaves) catch {
        return error.RootHashCheckUnavailable;
    };
    defer allocator.free(calculated);

    if (!equalHexIgnoreCase(manifest.root_hash, calculated)) {
        return error.RootHashMismatch;
    }
}

fn validateManifestPath(file_path: []const u8) ValidationError!void {
    path_module.validateRelative(file_path) catch {
        return error.InvalidPath;
    };
}

fn equalHexIgnoreCase(left: []const u8, right: []const u8) bool {
    if (left.len != right.len) return false;

    for (left, right) |left_byte, right_byte| {
        if (std.ascii.toLower(left_byte) != std.ascii.toLower(right_byte)) return false;
    }
    return true;
}

fn validateExclude(exclude: []const []const u8) ValidationError!void {
    // Glob 规则允许通配符和相对模式，因此这里不复用清单路径校验。
    // 只拒绝绝对路径和明显的父目录段，具体 glob 语法交给现成库解析。
    for (exclude) |pattern| {
        if (pattern.len == 0) return error.InvalidExclude;
        if (pattern[0] == '/') return error.InvalidExclude;
        if (pattern[0] == '\\') return error.InvalidExclude;
        if (pattern.len >= 3 and isAsciiLetter(pattern[0]) and pattern[1] == ':' and
            (pattern[2] == '/' or pattern[2] == '\\'))
        {
            return error.InvalidExclude;
        }
        if (std.mem.indexOf(u8, pattern, "../") != null) return error.InvalidExclude;
    }
}

fn isAsciiLetter(byte: u8) bool {
    return (byte >= 'A' and byte <= 'Z') or (byte >= 'a' and byte <= 'z');
}

fn validateOrderedUnique(path: []const u8, previous: []const u8) ValidationError!void {
    if (std.mem.eql(u8, path, previous)) return error.DuplicatePath;
    if (std.mem.lessThan(u8, path, previous)) return error.PathsNotSorted;
}

fn validateDigest(digest: []const u8) ValidationError!void {
    const prefix = "blake3-256:";
    if (digest.len != 75) return error.InvalidDigest;
    if (!std.mem.eql(u8, digest[0..prefix.len], prefix)) return error.InvalidDigest;

    for (digest[prefix.len..]) |byte| {
        if (!((byte >= '0' and byte <= '9') or
            (byte >= 'a' and byte <= 'f') or
            (byte >= 'A' and byte <= 'F')))
        {
            return error.InvalidDigest;
        }
    }
}

test "parse accepts a valid manifest" {
    const root_hash = try root_hash_module.calculate(std.testing.allocator, &.{});
    defer std.testing.allocator.free(root_hash);

    const json = try std.fmt.allocPrint(std.testing.allocator, "{{\"format\":1,\"game\":\"GTA\",\"version\":\"1.0.0\",\"platform\":\"windows-x64\",\"root_hash\":\"{s}\",\"exclude\":[\"*.log\"],\"files\":[],\"dirs\":[\"data\"]}}", .{root_hash});
    defer std.testing.allocator.free(json);

    var parsed = try parse(std.testing.allocator, json);
    defer parsed.deinit();

    try std.testing.expectEqual(format_version, parsed.value.format);
    try std.testing.expectEqualStrings("GTA", parsed.value.game);
}

test "root hash mismatch is rejected" {
    const manifest = Manifest{
        .format = format_version,
        .game = "GTA",
        .version = "1",
        .platform = "windows-x64",
        .root_hash = "blake3-256:0000000000000000000000000000000000000000000000000000000000000000",
        .exclude = &.{},
        .files = &.{.{
            .path = "Game.exe",
            .size = 123,
            .type = "file",
            .hash = "blake3-256:1111111111111111111111111111111111111111111111111111111111111111",
        }},
        .dirs = &.{},
    };

    try std.testing.expectError(error.RootHashMismatch, validateRootHash(std.testing.allocator, manifest));
}

test "parse rejects unsafe file path and unknown type" {
    const json =
        "{\"format\":1,\"game\":\"GTA\",\"version\":\"1\",\"platform\":\"windows-x64\"," ++
        "\"root_hash\":\"blake3-256:0000000000000000000000000000000000000000000000000000000000000000\"," ++
        "\"exclude\":[],\"files\":[{\"path\":\"data/../Game.exe\",\"size\":1,\"type\":\"file\",\"hash\":\"blake3-256:1111111111111111111111111111111111111111111111111111111111111111\"}],\"dirs\":[]}";

    try std.testing.expectError(error.InvalidPath, parse(std.testing.allocator, json));
}

test "unsupported format is rejected" {
    const manifest = Manifest{
        .format = 2,
        .game = "GTA",
        .version = "1",
        .platform = "windows-x64",
        .root_hash = "blake3-256:0000000000000000000000000000000000000000000000000000000000000000",
        .exclude = &.{},
        .files = &.{},
        .dirs = &.{},
    };

    try std.testing.expectError(error.UnsupportedFormat, validate(std.testing.allocator, manifest));
}

test "digest validation rejects prefix length and hex mistakes" {
    try std.testing.expectError(error.InvalidDigest, validateDigest("sha256:0000"));
    try std.testing.expectError(error.InvalidDigest, validateDigest("blake3-256:0000"));

    var invalid_hex: [75]u8 = undefined;
    @memcpy(invalid_hex[0..11], "blake3-256:");
    @memset(invalid_hex[11..], 'g');
    try std.testing.expectError(error.InvalidDigest, validateDigest(&invalid_hex));
}

test "file type and file paths are validated independently" {
    const root_hash = try root_hash_module.calculate(std.testing.allocator, &.{});
    defer std.testing.allocator.free(root_hash);

    const unknown_type = Manifest{
        .format = format_version,
        .game = "GTA",
        .version = "1",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .exclude = &.{},
        .files = &.{.{
            .path = "Game.exe",
            .size = 1,
            .type = "symlink",
            .hash = "blake3-256:1111111111111111111111111111111111111111111111111111111111111111",
        }},
        .dirs = &.{},
    };

    try std.testing.expectError(error.InvalidFileType, validate(std.testing.allocator, unknown_type));

    const unsafe_path = Manifest{
        .format = format_version,
        .game = "GTA",
        .version = "1",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .exclude = &.{},
        .files = &.{.{
            .path = "data\\Game.exe",
            .size = 1,
            .type = "file",
            .hash = "blake3-256:1111111111111111111111111111111111111111111111111111111111111111",
        }},
        .dirs = &.{},
    };

    try std.testing.expectError(error.InvalidPath, validate(std.testing.allocator, unsafe_path));
}

test "file entries must be sorted and unique" {
    const root_hash = try root_hash_module.calculate(std.testing.allocator, &.{});
    defer std.testing.allocator.free(root_hash);

    const valid_hash = "blake3-256:1111111111111111111111111111111111111111111111111111111111111111";
    const duplicate = Manifest{
        .format = format_version,
        .game = "GTA",
        .version = "1",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .exclude = &.{},
        .files = &.{
            .{ .path = "A.exe", .size = 1, .type = "file", .hash = valid_hash },
            .{ .path = "A.exe", .size = 1, .type = "file", .hash = valid_hash },
        },
        .dirs = &.{},
    };
    try std.testing.expectError(error.DuplicatePath, validate(std.testing.allocator, duplicate));

    const unsorted = Manifest{
        .format = format_version,
        .game = "GTA",
        .version = "1",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .exclude = &.{},
        .files = &.{
            .{ .path = "B.exe", .size = 1, .type = "file", .hash = valid_hash },
            .{ .path = "A.exe", .size = 1, .type = "file", .hash = valid_hash },
        },
        .dirs = &.{},
    };
    try std.testing.expectError(error.PathsNotSorted, validate(std.testing.allocator, unsorted));
}

test "directory entries must be sorted and unique" {
    const root_hash = try root_hash_module.calculate(std.testing.allocator, &.{});
    defer std.testing.allocator.free(root_hash);

    const duplicate = Manifest{
        .format = format_version,
        .game = "GTA",
        .version = "1",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .exclude = &.{},
        .files = &.{},
        .dirs = &.{ "data", "data" },
    };
    try std.testing.expectError(error.DuplicatePath, validate(std.testing.allocator, duplicate));

    const unsorted = Manifest{
        .format = format_version,
        .game = "GTA",
        .version = "1",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .exclude = &.{},
        .files = &.{},
        .dirs = &.{ "textures", "data" },
    };
    try std.testing.expectError(error.PathsNotSorted, validate(std.testing.allocator, unsorted));
}

test "exclude patterns reject unsafe forms" {
    const root_hash = try root_hash_module.calculate(std.testing.allocator, &.{});
    defer std.testing.allocator.free(root_hash);

    const invalid_patterns = [_][]const u8{ "", "/tmp/*.log", "saves/../*.log", "C:/tmp/*.log" };
    for (invalid_patterns) |pattern| {
        const manifest = Manifest{
            .format = format_version,
            .game = "GTA",
            .version = "1",
            .platform = "windows-x64",
            .root_hash = root_hash,
            .exclude = &.{pattern},
            .files = &.{},
            .dirs = &.{},
        };

        try std.testing.expectError(error.InvalidExclude, validate(std.testing.allocator, manifest));
    }
}

test "root hash comparison ignores hex case" {
    const root_hash = try root_hash_module.calculate(std.testing.allocator, &.{});
    defer std.testing.allocator.free(root_hash);

    var upper_hash = try std.testing.allocator.alloc(u8, root_hash.len);
    defer std.testing.allocator.free(upper_hash);
    @memcpy(upper_hash, root_hash);

    // 算法前缀保持不变，只把十六进制摘要部分转换为大写，测试大小写无关比较。
    for (upper_hash[11..]) |*byte| {
        byte.* = std.ascii.toUpper(byte.*);
    }

    const manifest = Manifest{
        .format = format_version,
        .game = "GTA",
        .version = "1",
        .platform = "windows-x64",
        .root_hash = upper_hash,
        .exclude = &.{},
        .files = &.{},
        .dirs = &.{},
    };

    try validate(std.testing.allocator, manifest);
}
