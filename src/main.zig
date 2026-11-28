const std = @import("std");
const logger = @import("logger");
const validator = @import("GTA_Validator");

pub const std_options: std.Options = .{ .logFn = logger.logFn };

pub fn main(init: std.process.Init) !void {
    try logger.setup(init.io, .{ .terminal = .{ .logfmt = .{ .hide_scope = true } } });
    defer logger.deinit();

    var cli = try validator.Cli.parse(init);
    defer cli.deinit();

    if (cli.isHelp()) return cli.help();

    const positionals = cli.positionals();
    if (positionals.len == 2 and std.mem.eql(u8, positionals[0], "scan")) {
        try scanCommand(init, positionals[1], cli.output(), cli.excludes());
        return;
    }

    try cli.help();
}

fn scanCommand(init: std.process.Init, root_path: []const u8, output_path: ?[]const u8, cli_excludes: []const []const u8) !void {
    const default_excludes = [_][]const u8{"*.log"};
    const excludes = if (cli_excludes.len > 0) cli_excludes else &default_excludes;
    var result = try validator.scanner.scan(init.gpa, init.io, root_path, excludes);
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

    if (output_path) |path| {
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
