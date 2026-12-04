const std = @import("std");
const logger = @import("logger");
const veonida = @import("veonida");

// CLI 入口只保留命令行工作流，不导入 GUI 模块，也不会拉取 GUI 图标资源。
pub const std_options: std.Options = .{ .logFn = logger.logFn };

pub fn main(init: std.process.Init) !void {
    try logger.setup(init.io, .{ .terminal = .{ .logfmt = .{ .hide_scope = true } } });
    defer logger.deinit();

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
