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

    const command = cli.subcommand() orelse return validator.gui.run(init);
    switch (command) {
        .scan => try cli.run(init, .scan),
        .validate => try cli.run(init, .validate),
        .blake3 => try cli.run(init, .blake3),
    }
}
