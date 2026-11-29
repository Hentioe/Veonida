const std = @import("std");
const validator = @import("GTA_Validator");

const DEFAULT_EXCLUDES = [_][]const u8{"*.log"};

pub fn run(init: std.process.Init, cli: *validator.Cli) !void {
    try cli.parseScan();
    if (cli.isScanHelp()) return cli.scanHelp();

    const args = try cli.getScanArgs();

    const excludes = if (args.excludes.len > 0) args.excludes else &DEFAULT_EXCLUDES;
    var result = try validator.scanner.scan(
        init.gpa,
        init.io,
        args.root_path,
        excludes,
        .{ .workers = args.workers },
    );
    defer result.deinit(init.gpa);

    const root_hash = result.root_hash orelse return error.RootHashUnavailable;
    const manifest = validator.manifest.Manifest{
        .format = validator.manifest.format_version,
        .game = "GTA",
        .version = "1.0.0",
        .platform = "windows-x64",
        .root_hash = root_hash,
        .excludes = excludes,
        .files = result.files.items,
        .symlinks = result.symlinks.items,
        .dirs = result.dirs.items,
    };

    var json: std.Io.Writer.Allocating = .init(init.gpa);
    defer json.deinit();
    try std.json.Stringify.value(manifest, .{ .whitespace = .indent_2 }, &json.writer);

    if (args.output) |path| {
        const file = try std.Io.Dir.cwd().createFile(init.io, path, .{});
        defer file.close(init.io);
        var buffer: [4096]u8 = undefined;
        var file_writer = file.writer(init.io, &buffer);
        try file_writer.interface.writeAll(json.written());
        try file_writer.interface.flush();
    } else {
        var stdout = std.Io.File.stdout();
        var buffer: [4096]u8 = undefined;
        var stdout_writer = stdout.writer(init.io, &buffer);
        try stdout_writer.interface.writeAll(json.written());
        try stdout_writer.interface.flush();
    }
}
