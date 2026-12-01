const std = @import("std");
const Io = std.Io;
const Cli = @import("../Cli.zig");
const scanner = @import("../scanner.zig");
const Manifest = @import("../Manifest.zig");

const DEFAULT_EXCLUDES = [_][]const u8{"*.log"};

pub fn run(init: std.process.Init, cli: *Cli) !void {
    try cli.parseScan();
    if (cli.isScanHelp()) return cli.scanHelp();

    const io = init.io;
    const gpa = init.gpa;
    const areana = init.arena.allocator();

    const args = try cli.getScanArgs();

    // 提前检查输出路径
    var output_path: ?[]u8 = null;
    if (args.output) |path| {
        Io.Dir.cwd().access(io, path, .{ .write = true }) catch |err| {
            std.log.err("Failed to access output path: {s}", .{path});
            return if (err == error.FileNotFound) error.NotFound else err;
        };

        const file_name = try std.fmt.allocPrint(areana, "{s}.{s}.{s}-{s}.manifest.json", .{ args.name, args.platform, args.version, args.source });
        output_path = try std.fs.path.join(areana, &.{ path, file_name });
    }

    const excludes = if (args.excludes.len > 0) args.excludes else &DEFAULT_EXCLUDES;
    var result = try scanner.scan(
        gpa,
        init.io,
        args.root_path,
        excludes,
        .{ .workers = args.workers },
    );
    defer result.deinit(gpa);

    const root_hash = result.root_hash orelse return error.RootHashUnavailable;
    const manifest: Manifest = .{
        .format = Manifest.format_version,
        .name = args.name,
        .platform = args.platform,
        .version = args.version,
        .source = args.source,
        .root_hash = root_hash,
        .excludes = excludes,
        .files = result.files.items,
        .symlinks = result.symlinks.items,
        .dirs = result.dirs.items,
    };

    var json: std.Io.Writer.Allocating = .init(init.gpa);
    defer json.deinit();
    try std.json.Stringify.value(manifest, .{ .whitespace = .indent_2 }, &json.writer);

    if (output_path) |path| {
        const file = try std.Io.Dir.cwd().createFile(init.io, path, .{});
        defer file.close(init.io);
        var buffer: [4096]u8 = undefined;
        var file_writer = file.writer(init.io, &buffer);
        try file_writer.interface.writeAll(json.written());
        try file_writer.interface.flush();
        std.log.info("Manifest file generated: {s}", .{path});
    } else {
        var stdout = std.Io.File.stdout();
        var buffer: [4096]u8 = undefined;
        var stdout_writer = stdout.writer(init.io, &buffer);
        try stdout_writer.interface.writeAll(json.written());
        try stdout_writer.interface.flush();
    }
}
