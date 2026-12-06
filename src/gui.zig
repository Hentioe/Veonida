const std = @import("std");
const nanoui = @import("nanoui");
const Main = @import("gui/Main.zig");

pub const audio = @import("gui/audio.zig");

pub fn run(app_init: std.process.Init) !void {
    std.log.info("Starting GUI application...", .{});
    const app = try nanoui.App.create(app_init, .{ .name = "Veonida" });
    defer app.destroy();

    var main: Main = try .init(app, app_init.io, app_init.gpa);
    try main.open(app);

    try app.run();
}
