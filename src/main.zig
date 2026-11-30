const std = @import("std");
const logger = @import("logger");
const validator = @import("GTA_Validator");
const features = @import("features.zig");

pub const std_options: std.Options = .{ .logFn = logger.logFn };

pub fn main(init: std.process.Init) !void {
    try logger.setup(init.io, .{ .terminal = .{ .logfmt = .{ .hide_scope = true } } });
    defer logger.deinit();

    var cli = try validator.Cli.parse(init);
    defer cli.deinit();

    if (cli.isHelp()) return cli.help();

    const command = cli.subcommand() orelse return validator.app.run(init);
    switch (command) {
        .scan => try features.scan.run(init, &cli),
        .validate => try features.validate.run(init, &cli),
        .blake3 => try features.blake3.run(init, &cli),
    }
}
