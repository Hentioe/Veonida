const std = @import("std");
const nanoui = @import("nanoui");
const Main = @import("gui/Main.zig");

pub const audio = @import("gui/audio.zig");

pub fn run(app_init: std.process.Init) !void {
    std.log.info("Starting GUI application...", .{});
    const app = try nanoui.App.create(app_init, .{ .name = "Veonida" });
    defer app.destroy();

    // nanoui 在创建时已初始化 Windows COM apartment；在该作用域下创建音频引擎，
    // 避免 WASAPI/COM 提前初始化到不受 nanoui 消息循环管理的线程状态中。
    try audio.init(app_init.gpa);
    defer audio.deinit();

    var main: Main = try .init(app, app_init.io, app_init.gpa);
    try main.open(app);

    try app.run();
}
