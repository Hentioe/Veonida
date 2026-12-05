const std = @import("std");
const veonida = @import("veonida");

// 锚定中文表格映射，防止界面和 CLI 改回直接输出原始枚举 tag。
test "validator enum names are localized" {
    try std.testing.expectEqualStrings("摘要不一致", veonida.validator.ResultKind.file_hash_mismatch.zhName());
    try std.testing.expectEqualStrings("已通过", veonida.validator.ResultSeverity.passed.zhName());
    try std.testing.expectEqualStrings("非致命", veonida.validator.ResultSeverity.non_fatal.zhName());
    try std.testing.expectEqualStrings("致命", veonida.validator.ResultSeverity.fatal.zhName());
}

// 固定夹具中同时包含普通文件、目录和三种符号链接；
// 清单直接由预期条目构造，测试不会通过扫描器间接生成清单，避免把两条功能串在一起。
test "validator accepts a matching fixture manifest" {
    const io = std.testing.io;
    const excludes = [_][]const u8{ "*.log", "saves/**" };

    const files = [_]veonida.Manifest.FileEntry{
        .{ .path = "Game.exe", .size = 32, .type = "file", .hash = "blake3-256:5b449bf54d6056bc72d6d619b5b5e9c4c17c907b143f5bc0bfa81278a9a30a33" },
        .{ .path = "README.txt", .size = 88, .type = "file", .hash = "blake3-256:946f2a4c3e619246f5cd69afd1bcd1cc418b3ef54083bc013a4d9ad412221094" },
        .{ .path = "bin/launcher.exe", .size = 53, .type = "file", .hash = "blake3-256:9f94c6f3c7a5033c112c1a7988c6310bba516cf8cd0e01899e0c248f5b5e8078" },
        .{ .path = "data/config.ini", .size = 60, .type = "file", .hash = "blake3-256:05b4f1917165dfc69b4fe5bd8addeaf72d011e535339951fafa1357d59a5b72f" },
        .{ .path = "data/textures/road.dds", .size = 68, .type = "file", .hash = "blake3-256:36842ab86fcb02be249a523d5513af89e98871147a3c342785d74ff51cc02d29" },
    };
    const symlinks = [_]veonida.Manifest.SymlinkEntry{
        .{ .path = "Game-link.exe", .target = "Game.exe" },
        .{ .path = "data-link", .target = "../data" },
        .{ .path = "external-link.txt", .target = "../external.txt" },
    };
    const dirs = [_][]const u8{ "bin", "data", "data/textures", "logs" };

    const manifest = veonida.Manifest{
        .format = veonida.Manifest.format_version,
        .name = "GTA",
        .version = "1.0.0",
        .platform = "windows-x64",
        .root_hash = "blake3-256:1e82c6610c4d9ee9de1e7734a72066d196a8eced1379b7d539e38555d35c62a6",
        .excludes = &excludes,
        .files = &files,
        .symlinks = &symlinks,
        .dirs = &dirs,
    };

    var report = try veonida.validator.validate(
        std.testing.allocator,
        io,
        manifest,
        "tests/fixtures/game",
        .{},
    );
    defer report.deinit(std.testing.allocator);

    var saw_file_match = false;
    var saw_dir_match = false;
    var saw_symlink_match = false;
    for (report.results.items) |result| {
        if (result.kind == .file_matched) saw_file_match = true;
        if (result.kind == .dir_matched) saw_dir_match = true;
        if (result.kind == .symlink_matched) saw_symlink_match = true;
    }
    try std.testing.expect(saw_file_match);
    try std.testing.expect(saw_dir_match);
    try std.testing.expect(saw_symlink_match);
    try std.testing.expect(report.status() == .valid);
}

// 缺失目录和新增条目只属于非致命差异，报告状态应为 NonFatal 且布尔接口仍然有效。
test "validator reports non-fatal status for missing and added entries" {
    const io = std.testing.io;
    const root_hash = try veonida.merkle_root.calculate(std.testing.allocator, &.{});
    defer std.testing.allocator.free(root_hash);

    const dirs = [_][]const u8{"missing-directory"};
    const manifest = veonida.Manifest{
        .format = veonida.Manifest.format_version,
        .name = "GTA",
        .version = "1.0.0",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .excludes = &.{},
        .files = &.{},
        .symlinks = &.{},
        .dirs = &dirs,
    };

    var report = try veonida.validator.validate(
        std.testing.allocator,
        io,
        manifest,
        "tests/fixtures/game",
        .{},
    );
    defer report.deinit(std.testing.allocator);

    try std.testing.expect(report.status() == .non_fatal);
}

// 外部取消对象可以在验证线程启动前就被置位；验证器必须直接返回取消错误而不读取目录。
test "validator honours pre-start cancellation" {
    const io = std.testing.io;
    const root_hash = try veonida.merkle_root.calculate(std.testing.allocator, &.{});
    defer std.testing.allocator.free(root_hash);

    const manifest = veonida.Manifest{
        .format = veonida.Manifest.format_version,
        .name = "GTA",
        .version = "1.0.0",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .excludes = &.{},
        .files = &.{},
        .symlinks = &.{},
        .dirs = &.{},
    };

    var cancellation = veonida.validator.Cancellation{};
    cancellation.cancel();

    try std.testing.expectError(error.OperationCancelled, veonida.validator.validate(
        std.testing.allocator,
        io,
        manifest,
        "tests/fixtures/game",
        .{ .cancellation = &cancellation },
    ));
}

// 将 Game.exe 的期望尺寸故意改为 1 字节；真实文件仍为 32 字节。
// 该测试验证尺寸优先于哈希，即使摘要恰好来自真实内容，也只能报告尺寸不一致。
test "validator reports file size mismatch" {
    const io = std.testing.io;

    const mismatched_hash = "blake3-256:5b449bf54d6056bc72d6d619b5b5e9c4c17c907b143f5bc0bfa81278a9a30a33";
    var mismatched_files = [_]veonida.Manifest.FileEntry{
        .{
            .path = "Game.exe",
            .size = 1,
            .type = "file",
            .hash = mismatched_hash,
        },
    };

    // 构造文件摘要对应的叶子数据，只为了让清单先通过格式和 Merkle 根校验。
    var leaf_hash: [32]u8 = undefined;
    _ = try std.fmt.hexToBytes(&leaf_hash, mismatched_hash[11..]);
    var mismatched_leaves = [_]veonida.merkle_root.Leaf{
        .{
            .path = "Game.exe",
            .size = 1,
            .hash = leaf_hash,
        },
    };
    const root_hash = try veonida.merkle_root.calculate(
        std.testing.allocator,
        &mismatched_leaves,
    );
    defer std.testing.allocator.free(root_hash);

    const manifest = veonida.Manifest{
        .format = veonida.Manifest.format_version,
        .name = "GTA",
        .version = "1.0.0",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .excludes = &.{},
        .files = &mismatched_files,
        .symlinks = &.{},
        .dirs = &.{},
    };

    var report = try veonida.validator.validate(
        std.testing.allocator,
        io,
        manifest,
        "tests/fixtures/game",
        .{},
    );
    defer report.deinit(std.testing.allocator);

    // 只按精确状态和规范化路径查找，避免测试被报告中新增或缺失条目的顺序影响。
    var found_size_mismatch = false;
    for (report.results.items) |issue| {
        if (issue.kind == .file_size_mismatch and
            std.mem.eql(u8, issue.path, "Game.exe"))
        {
            found_size_mismatch = true;
        }
    }
    try std.testing.expect(found_size_mismatch);
    try std.testing.expect(report.status() == .invalid);
}

// 摘要错误与尺寸错误都属于致命差异，但该测试使用真实尺寸，确保只有并行哈希才能触发。
test "validator reports fatal file hash mismatch" {
    const io = std.testing.io;

    const mismatched_hash = "blake3-256:0000000000000000000000000000000000000000000000000000000000000000";
    var mismatched_files = [_]veonida.Manifest.FileEntry{
        .{
            .path = "Game.exe",
            .size = 32,
            .type = "file",
            .hash = mismatched_hash,
        },
    };

    var leaf_hash: [32]u8 = undefined;
    _ = try std.fmt.hexToBytes(&leaf_hash, mismatched_hash[11..]);
    var mismatched_leaves = [_]veonida.merkle_root.Leaf{
        .{ .path = "Game.exe", .size = 32, .hash = leaf_hash },
    };
    const root_hash = try veonida.merkle_root.calculate(
        std.testing.allocator,
        &mismatched_leaves,
    );
    defer std.testing.allocator.free(root_hash);

    const manifest = veonida.Manifest{
        .format = veonida.Manifest.format_version,
        .name = "GTA",
        .version = "1.0.0",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .excludes = &.{},
        .files = &mismatched_files,
        .symlinks = &.{},
        .dirs = &.{},
    };

    var report = try veonida.validator.validate(
        std.testing.allocator,
        io,
        manifest,
        "tests/fixtures/game",
        .{},
    );
    defer report.deinit(std.testing.allocator);

    // 哈希差异必须立即成为报告中的致命状态，不能继续汇总其他本地条目。
    var found_hash_mismatch = false;
    for (report.results.items) |issue| {
        if (issue.kind == .file_hash_mismatch and
            std.mem.eql(u8, issue.path, "Game.exe"))
        {
            found_hash_mismatch = true;
        }
    }
    try std.testing.expect(found_hash_mismatch);
    try std.testing.expect(report.status() == .invalid);
}

// 报告同时包含致命和非致命 issue 时，表格展示必须先列出致命差异。
test "report sorts fatal issues before non-fatal issues" {
    const root_hash = try veonida.merkle_root.calculate(std.testing.allocator, &.{});
    defer std.testing.allocator.free(root_hash);

    const manifest = veonida.Manifest{
        .format = veonida.Manifest.format_version,
        .name = "GTA",
        .version = "1.0.0",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .excludes = &.{},
        .files = &.{},
        .dirs = &.{},
    };

    var report = try veonida.validator.validate(
        std.testing.allocator,
        std.testing.io,
        manifest,
        "tests/fixtures/game",
        .{},
    );
    defer report.deinit(std.testing.allocator);

    try report.appendResult(std.testing.allocator, .file_added, "added.txt", null, null);
    try report.appendResult(std.testing.allocator, .file_size_mismatch, "changed.txt", null, null);
    report.sortIssues();

    var saw_non_fatal = false;
    for (report.results.items) |issue| {
        if (issue.severity == .non_fatal) saw_non_fatal = true;
        if (issue.severity == .fatal) try std.testing.expect(!saw_non_fatal);
    }
}

test "validator reports monotonic file count progress" {
    const io = std.testing.io;
    const root_hash = try veonida.merkle_root.calculate(std.testing.allocator, &.{});
    defer std.testing.allocator.free(root_hash);

    const manifest = veonida.Manifest{
        .format = veonida.Manifest.format_version,
        .name = "GTA",
        .version = "1.0.0",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .excludes = &.{},
        .files = &.{},
        .dirs = &.{},
    };

    var progress = ProgressRecorder{};
    var report = try veonida.validator.validate(
        std.testing.allocator,
        io,
        manifest,
        "tests/fixtures/game",
        .{
            .progress = .{
                .callback = ProgressRecorder.callback,
                .context = @ptrCast(&progress),
            },
        },
    );
    defer report.deinit(std.testing.allocator);

    try std.testing.expect(progress.count == 1);
    try std.testing.expect(progress.last.total_files == 0);
    try std.testing.expect(progress.monotonic);
}

// 符号链接缺失属于其它差异；完整报告收口时必须发布非零的其它计数。
test "validator reports missing symlink as other progress" {
    const io = std.testing.io;
    const root_hash = try veonida.merkle_root.calculate(std.testing.allocator, &.{});
    defer std.testing.allocator.free(root_hash);

    const symlinks = [_]veonida.Manifest.SymlinkEntry{
        .{ .path = "missing-link", .target = "missing-target" },
    };
    const manifest = veonida.Manifest{
        .format = veonida.Manifest.format_version,
        .name = "GTA",
        .version = "1.0.0",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .excludes = &.{},
        .files = &.{},
        .dirs = &.{},
        .symlinks = &symlinks,
    };

    var progress = ProgressRecorder{};
    var report = try veonida.validator.validate(
        std.testing.allocator,
        io,
        manifest,
        "tests/fixtures/game",
        .{
            .progress = .{
                .callback = ProgressRecorder.callback,
                .context = @ptrCast(&progress),
            },
        },
    );
    defer report.deinit(std.testing.allocator);

    var saw_missing_symlink = false;
    for (report.results.items) |result| {
        if (result.kind == .symlink_missing) saw_missing_symlink = true;
    }
    try std.testing.expect(saw_missing_symlink);
    try std.testing.expect(progress.last.other_files > 0);
    try std.testing.expect(progress.monotonic);
}

const ProgressRecorder = struct {
    count: usize = 0,
    last: veonida.validator.ProgressInfo = .{
        .consistent_files = 0,
        .modified_files = 0,
        .missing_files = 0,
        .other_files = 0,
        .total_files = 0,
    },
    monotonic: bool = true,

    fn callback(ctx: *anyopaque, info: veonida.validator.ProgressInfo) void {
        const self: *ProgressRecorder = @ptrCast(@alignCast(ctx));
        const before = self.last.consistent_files + self.last.modified_files + self.last.missing_files + self.last.other_files;
        const after = info.consistent_files + info.modified_files + info.missing_files + info.other_files;
        if (self.count > 0 and after < before) self.monotonic = false;
        self.last = info;
        self.count += 1;
    }
};

// worker 参数为零时必须在清单校验和目录遍历前失败，不能由任务数量推导出线程数。
test "validator rejects zero workers" {
    const root_hash = try veonida.merkle_root.calculate(std.testing.allocator, &.{});
    defer std.testing.allocator.free(root_hash);

    const manifest = veonida.Manifest{
        .format = veonida.Manifest.format_version,
        .name = "GTA",
        .version = "1.0.0",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .excludes = &.{},
        .files = &.{},
        .dirs = &.{},
    };

    try std.testing.expectError(
        error.InvalidWorkers,
        veonida.validator.validate(
            std.testing.allocator,
            std.testing.io,
            manifest,
            "tests/fixtures/game",
            .{ .workers = 0 },
        ),
    );
}
