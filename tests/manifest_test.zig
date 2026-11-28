const std = @import("std");
const gta = @import("GTA_Validator");
const manifest_api = gta.manifest;
const merkle_root = gta.merkle_root;

// 所有清单测试都通过公开 parse 或 validate API 验证行为，不依赖内部私有实现。
test "parse accepts a valid manifest" {
    const root_hash = try merkle_root.calculate(std.testing.allocator, &.{});
    defer std.testing.allocator.free(root_hash);

    const json = try std.fmt.allocPrint(std.testing.allocator, "{{\"format\":1,\"game\":\"GTA\",\"version\":\"1.0.0\",\"platform\":\"windows-x64\",\"root_hash\":\"{s}\",\"excludes\":[\"*.log\"],\"files\":[],\"dirs\":[\"data\"]}}", .{root_hash});
    defer std.testing.allocator.free(json);

    var parsed = try manifest_api.parse(std.testing.allocator, json);
    defer parsed.deinit();

    try std.testing.expectEqual(manifest_api.format_version, parsed.value.format);
    try std.testing.expectEqualStrings("GTA", parsed.value.game);
}

test "root hash mismatch is rejected" {
    const manifest = manifest_api.Manifest{
        .format = manifest_api.format_version,
        .game = "GTA",
        .version = "1",
        .platform = "windows-x64",
        .root_hash = "blake3-256:0000000000000000000000000000000000000000000000000000000000000000",
        .excludes = &.{},
        .files = &.{.{
            .path = "Game.exe",
            .size = 123,
            .type = "file",
            .hash = "blake3-256:1111111111111111111111111111111111111111111111111111111111111111",
        }},
        .dirs = &.{},
    };

    try std.testing.expectError(error.RootHashMismatch, manifest_api.validateRootHash(std.testing.allocator, manifest));
}

test "parse rejects unsafe file path and unknown type" {
    const json =
        "{\"format\":1,\"game\":\"GTA\",\"version\":\"1\",\"platform\":\"windows-x64\"," ++
        "\"root_hash\":\"blake3-256:0000000000000000000000000000000000000000000000000000000000000000\"," ++
        "\"excludes\":[],\"files\":[{\"path\":\"data/../Game.exe\",\"size\":1,\"type\":\"file\",\"hash\":\"blake3-256:1111111111111111111111111111111111111111111111111111111111111111\"}],\"dirs\":[]}";

    try std.testing.expectError(error.InvalidPath, manifest_api.parse(std.testing.allocator, json));
}

test "unsupported format is rejected" {
    const manifest = manifest_api.Manifest{
        .format = 2,
        .game = "GTA",
        .version = "1",
        .platform = "windows-x64",
        .root_hash = "blake3-256:0000000000000000000000000000000000000000000000000000000000000000",
        .excludes = &.{},
        .files = &.{},
        .dirs = &.{},
    };

    try std.testing.expectError(error.UnsupportedFormat, manifest_api.validate(std.testing.allocator, manifest));
}

test "digest validation rejects prefix length and hex mistakes" {
    const invalid_digests = [_][]const u8{
        "sha256:0000",
        "blake3-256:0000",
    };

    for (invalid_digests) |digest| {
        const manifest = manifest_api.Manifest{
            .format = manifest_api.format_version,
            .game = "GTA",
            .version = "1",
            .platform = "windows-x64",
            .root_hash = digest,
            .excludes = &.{},
            .files = &.{},
            .dirs = &.{},
        };
        try std.testing.expectError(error.InvalidDigest, manifest_api.validate(std.testing.allocator, manifest));
    }

    var invalid_hex: [75]u8 = undefined;
    @memcpy(invalid_hex[0..11], "blake3-256:");
    @memset(invalid_hex[11..], 'g');
    const manifest = manifest_api.Manifest{
        .format = manifest_api.format_version,
        .game = "GTA",
        .version = "1",
        .platform = "windows-x64",
        .root_hash = &invalid_hex,
        .excludes = &.{},
        .files = &.{},
        .dirs = &.{},
    };
    try std.testing.expectError(error.InvalidDigest, manifest_api.validate(std.testing.allocator, manifest));
}

test "file type and file paths are validated independently" {
    const root_hash = try merkle_root.calculate(std.testing.allocator, &.{});
    defer std.testing.allocator.free(root_hash);

    const unknown_type = manifest_api.Manifest{
        .format = manifest_api.format_version,
        .game = "GTA",
        .version = "1",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .excludes = &.{},
        .files = &.{.{
            .path = "Game.exe",
            .size = 1,
            .type = "symlink",
            .hash = "blake3-256:1111111111111111111111111111111111111111111111111111111111111111",
        }},
        .dirs = &.{},
    };
    try std.testing.expectError(error.InvalidFileType, manifest_api.validate(std.testing.allocator, unknown_type));

    const unsafe_path = manifest_api.Manifest{
        .format = manifest_api.format_version,
        .game = "GTA",
        .version = "1",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .excludes = &.{},
        .files = &.{.{
            .path = "data\\Game.exe",
            .size = 1,
            .type = "file",
            .hash = "blake3-256:1111111111111111111111111111111111111111111111111111111111111111",
        }},
        .dirs = &.{},
    };
    try std.testing.expectError(error.InvalidPath, manifest_api.validate(std.testing.allocator, unsafe_path));
}

test "file entries must be sorted and unique" {
    const root_hash = try merkle_root.calculate(std.testing.allocator, &.{});
    defer std.testing.allocator.free(root_hash);

    const valid_hash = "blake3-256:1111111111111111111111111111111111111111111111111111111111111111";
    const duplicate = manifest_api.Manifest{
        .format = manifest_api.format_version,
        .game = "GTA",
        .version = "1",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .excludes = &.{},
        .files = &.{
            .{ .path = "A.exe", .size = 1, .type = "file", .hash = valid_hash },
            .{ .path = "A.exe", .size = 1, .type = "file", .hash = valid_hash },
        },
        .dirs = &.{},
    };
    try std.testing.expectError(error.DuplicatePath, manifest_api.validate(std.testing.allocator, duplicate));

    const unsorted = manifest_api.Manifest{
        .format = manifest_api.format_version,
        .game = "GTA",
        .version = "1",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .excludes = &.{},
        .files = &.{
            .{ .path = "B.exe", .size = 1, .type = "file", .hash = valid_hash },
            .{ .path = "A.exe", .size = 1, .type = "file", .hash = valid_hash },
        },
        .dirs = &.{},
    };
    try std.testing.expectError(error.PathsNotSorted, manifest_api.validate(std.testing.allocator, unsorted));
}

test "directory entries must be sorted and unique" {
    const root_hash = try merkle_root.calculate(std.testing.allocator, &.{});
    defer std.testing.allocator.free(root_hash);

    const duplicate = manifest_api.Manifest{
        .format = manifest_api.format_version,
        .game = "GTA",
        .version = "1",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .excludes = &.{},
        .files = &.{},
        .dirs = &.{ "data", "data" },
    };
    try std.testing.expectError(error.DuplicatePath, manifest_api.validate(std.testing.allocator, duplicate));

    const unsorted = manifest_api.Manifest{
        .format = manifest_api.format_version,
        .game = "GTA",
        .version = "1",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .excludes = &.{},
        .files = &.{},
        .dirs = &.{ "textures", "data" },
    };
    try std.testing.expectError(error.PathsNotSorted, manifest_api.validate(std.testing.allocator, unsorted));
}

test "exclude patterns reject unsafe forms" {
    const root_hash = try merkle_root.calculate(std.testing.allocator, &.{});
    defer std.testing.allocator.free(root_hash);

    const invalid_patterns = [_][]const u8{ "", "/tmp/*.log", "saves/../*.log", "C:/tmp/*.log" };
    for (invalid_patterns) |pattern| {
        const manifest = manifest_api.Manifest{
            .format = manifest_api.format_version,
            .game = "GTA",
            .version = "1",
            .platform = "windows-x64",
            .root_hash = root_hash,
            .excludes = &.{pattern},
            .files = &.{},
            .dirs = &.{},
        };
        try std.testing.expectError(error.InvalidExclude, manifest_api.validate(std.testing.allocator, manifest));
    }
}

test "root hash comparison ignores hex case" {
    const root_hash = try merkle_root.calculate(std.testing.allocator, &.{});
    defer std.testing.allocator.free(root_hash);

    var upper_hash = try std.testing.allocator.alloc(u8, root_hash.len);
    defer std.testing.allocator.free(upper_hash);
    @memcpy(upper_hash, root_hash);

    // 算法前缀保持不变，只把十六进制摘要部分转换为大写，测试大小写无关比较。
    for (upper_hash[11..]) |*byte| {
        byte.* = std.ascii.toUpper(byte.*);
    }

    const manifest = manifest_api.Manifest{
        .format = manifest_api.format_version,
        .game = "GTA",
        .version = "1",
        .platform = "windows-x64",
        .root_hash = upper_hash,
        .excludes = &.{},
        .files = &.{},
        .dirs = &.{},
    };
    try manifest_api.validate(std.testing.allocator, manifest);
}
