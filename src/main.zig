const std = @import("std");
const logger = @import("logger");
const validator = @import("GTA_Validator");

pub const std_options: std.Options = .{ .logFn = logger.logFn };

pub fn main(init: std.process.Init) !void {
    try logger.setup(init.io, .{});
    defer logger.deinit();

    var cli = try validator.Cli.parse(init);
    defer cli.deinit();

    if (cli.isHelp()) return cli.help();

    std.log.info("Hello from GTA-Validator!", .{});
}
