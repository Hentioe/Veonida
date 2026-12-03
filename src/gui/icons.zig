const nanoui = @import("nanoui");
const ui = nanoui.ui;

pub const external_link = @import("icons/external_link.zig");

pub const Options = struct {
    size: f32,
    color: ?ui.Color = null,
};
