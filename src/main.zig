const std = @import("std");
const logger = @import("logger");
const veonida = @import("veonida");
const build_options = @import("build_options");

pub const std_options: std.Options = .{ .logFn = logger.logFn };

pub fn main(init: std.process.Init) !void {
    try logger.setup(init.io, .{ .terminal = .{ .logfmt = .{ .hide_scope = true } } });
    defer logger.deinit();

    if (build_options.gui) {
        try veonida.gui.run(init);
    } else {
        var cli = try veonida.Cli.parse(init);
        defer cli.deinit();

        if (cli.isHelp()) return cli.help();

        const command = cli.subcommand() orelse return cli.help();
        switch (command) {
            .scan => try cli.run(init, .scan),
            .validate => try cli.run(init, .validate),
            .blake3 => try cli.run(init, .blake3),
        }
    }
}
