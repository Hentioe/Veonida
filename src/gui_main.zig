const std = @import("std");
const logger = @import("logger");
const gui = @import("gui");
const audio = gui.audio;

// logger 的日志函数需要从可执行文件根模块向 std 暴露，
// 否则程序启动和运行时可能无法使用项目统一的日志格式。
pub const std_options: std.Options = .{ .logFn = logger.logFn };

pub fn main(init: std.process.Init) !void {
    try logger.setup(init.io, .{ .terminal = .{ .logfmt = .{ .hide_scope = true } } });
    defer logger.deinit();

    // 初始化音频系统
    try audio.init(init.gpa);
    defer audio.deinit();

    try gui.run(init);
}
