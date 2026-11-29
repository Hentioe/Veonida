const std = @import("std");
const validator = @import("GTA_Validator");

const DEFAULT_EXCLUDES = [_][]const u8{"*.log"};

pub fn run(init: std.process.Init, cli: *validator.Cli) !void {
    try cli.parseScan();
    if (cli.isScanHelp()) return cli.scanHelp();

    const gpa = init.gpa;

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
    const manifest = validator.Manifest{
        .format = validator.Manifest.format_version,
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

    if (args.output) |path| {
        const file_name = try std.fmt.allocPrint(gpa, "{s}.{s}.{s}-{s}.manifest.json", .{ args.name, args.platform, args.version, args.source });
        defer gpa.free(file_name);
        const full_path = try std.fs.path.join(gpa, &.{ path, file_name });
        defer gpa.free(full_path);
        const file = try std.Io.Dir.cwd().createFile(init.io, full_path, .{});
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
