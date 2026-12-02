const nanoui = @import("nanoui");
const ui = nanoui.ui;
const shared = @import("shared.zig");

pub fn get() ui.Theme {
    var my_theme = ui.Theme.light;
    my_theme.surface = shared.COLOR_THEME_SURFACE;
    return my_theme;
}
