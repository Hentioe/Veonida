const nanoui = @import("nanoui");
const ui = nanoui.ui;
const Options = @import("../icons.zig").Options;

const svg =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="1em" height="1em" viewBox="0 0 16 16">
    \\  <path fill="currentColor" d="M14 2H8v2h3.586l-6.293 6.293l1.414 1.414L13 5.414V9h2V3a1 1 0 0 0-1-1Z" />
    \\</svg>
;

pub fn view(c: *ui.Context, options: Options) bool {
    return ui.svg(c, .{
        .key = "external-link",
        .bytes = svg,
        .size = options.size,
        .color = options.color orelse c.theme.text,
    });
}
