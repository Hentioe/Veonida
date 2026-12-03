const nanoui = @import("nanoui");
const ui = nanoui.ui;
const shared = @import("shared.zig");

pub fn get() ui.Theme {
    var copied = ui.Theme.light;
    copied.surface = shared.COLOR_THEME_SURFACE;

    return copied;
}
