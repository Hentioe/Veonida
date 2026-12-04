const std = @import("std");
const veonida = @import("veonida");
const scanner = veonida.scanner;
const Manifest = veonida.Manifest;

test "parallel scan matches default scan" {
    const io = std.testing.io;
    const excludes = [_][]const u8{ "*.log", "saves/**" };

    var sequential = try scanner.scan(std.testing.allocator, io, "tests/fixtures/game", &excludes, .{});
    defer sequential.deinit(std.testing.allocator);

    var parallel = try scanner.scan(
        std.testing.allocator,
        io,
        "tests/fixtures/game",
        &excludes,
        .{ .workers = 2 },
    );
    defer parallel.deinit(std.testing.allocator);

    try std.testing.expectEqual(sequential.files.items.len, parallel.files.items.len);
    for (sequential.files.items, parallel.files.items) |expected, actual| {
        try std.testing.expectEqualStrings(expected.path, actual.path);
        try std.testing.expectEqual(expected.size, actual.size);
        try std.testing.expectEqualStrings(expected.hash, actual.hash);
    }
    try std.testing.expectEqualStrings(sequential.root_hash.?, parallel.root_hash.?);
}

test "zero scan workers is rejected" {
    const io = std.testing.io;
    const excludes = [_][]const u8{};

    try std.testing.expectError(
        error.InvalidWorkers,
        scanner.scan(std.testing.allocator, io, "tests/fixtures/game", &excludes, .{ .workers = 0 }),
    );
}

test "scan fixture with exclusions and symlinks" {
    const io = std.testing.io;
    const excludes = [_][]const u8{ "*.log", "saves/**" };

    // 固定夹具的字节内容不得变化，因此扫描结果可精确覆盖文件、链接和目录行为。
    var result = try scanner.scan(std.testing.allocator, io, "tests/fixtures/game", &excludes, .{});
    defer result.deinit(std.testing.allocator);

    const expected_files = [_]struct {
        path: []const u8,
        size: u64,
        hash: []const u8,
    }{
        .{ .path = "Game.exe", .size = 32, .hash = "blake3-256:5b449bf54d6056bc72d6d619b5b5e9c4c17c907b143f5bc0bfa81278a9a30a33" },
        .{ .path = "README.txt", .size = 88, .hash = "blake3-256:946f2a4c3e619246f5cd69afd1bcd1cc418b3ef54083bc013a4d9ad412221094" },
        .{ .path = "bin/launcher.exe", .size = 53, .hash = "blake3-256:9f94c6f3c7a5033c112c1a7988c6310bba516cf8cd0e01899e0c248f5b5e8078" },
        .{ .path = "data/config.ini", .size = 60, .hash = "blake3-256:05b4f1917165dfc69b4fe5bd8addeaf72d011e535339951fafa1357d59a5b72f" },
        .{ .path = "data/textures/road.dds", .size = 68, .hash = "blake3-256:36842ab86fcb02be249a523d5513af89e98871147a3c342785d74ff51cc02d29" },
    };

    try std.testing.expectEqual(expected_files.len, result.files.items.len);
    for (expected_files, result.files.items) |expected, actual| {
        try std.testing.expectEqualStrings(expected.path, actual.path);
        try std.testing.expectEqual(expected.size, actual.size);
        try std.testing.expectEqualStrings(expected.hash, actual.hash);
        try std.testing.expectEqualStrings("file", actual.type);
    }

    const expected_symlinks = [_]Manifest.SymlinkEntry{
        .{ .path = "Game-link.exe", .target = "Game.exe" },
        .{ .path = "data-link", .target = "../data" },
        .{ .path = "external-link.txt", .target = "../external.txt" },
    };
    try std.testing.expectEqual(expected_symlinks.len, result.symlinks.items.len);
    for (expected_symlinks, result.symlinks.items) |expected, actual| {
        try std.testing.expectEqualStrings(expected.path, actual.path);
        try std.testing.expectEqualStrings(expected.target, actual.target);
    }

    const expected_dirs = [_][]const u8{ "bin", "data", "data/textures", "logs" };
    try std.testing.expectEqual(expected_dirs.len, result.dirs.items.len);
    for (expected_dirs, result.dirs.items) |expected, actual| {
        try std.testing.expectEqualStrings(expected, actual);
    }

    // 根哈希由排序后的完整文件叶子重建，固定值同时覆盖哈希、尺寸、路径和 Merkle 规则。
    try std.testing.expect(result.root_hash != null);
    try std.testing.expectEqualStrings(
        "blake3-256:1e82c6610c4d9ee9de1e7734a72066d196a8eced1379b7d539e38555d35c62a6",
        result.root_hash.?,
    );

    const manifest = Manifest{
        .format = Manifest.format_version,
        .name = "GTA",
        .version = "1.0.0",
        .platform = "windows-x64",
        .source = "test",
        .root_hash = result.root_hash.?,
        .excludes = &excludes,
        .files = result.files.items,
        .symlinks = result.symlinks.items,
        .dirs = result.dirs.items,
    };

    try Manifest.validateRootHash(std.testing.allocator, manifest);
}
