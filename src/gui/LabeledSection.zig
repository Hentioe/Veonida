const nanoui = @import("nanoui");
const ui = nanoui.ui;
const shared = @import("shared.zig");
const Self = @This();

// 带统一 label 的 section 组件。
// 它不是裸 ui.Div：组件持有自己的上下文和外层容器，并对外提供组件级 end()。
// 内部仍可以像普通 nanoui 界面一样继续创建任意层级的嵌套 div。
container: ui.Div,

/// 创建一个“全宽 column + label”的通用 section 对象。
/// 它会先打开自身外层容器，再绘制统一 label；具体内容由调用方继续写入。
pub fn begin(c: *ui.Context, label: []const u8) Self {
    const container = ui.div(c)
        .column()
        .p(shared.PADDING_SECONDARY)
        .bg(shared.COLOR_BG_SECONDARY)
        .rounded(shared.RADIUS_PRIMARY)
        .border(shared.COLOR_CARD_BORDER)
        .gap(6)
        .wFull();

    ui.text(c, label, .{
        .size = 13,
        .weight = .bold,
        .color = shared.COLOR_TEXT_LABEL,
    });

    return .{
        .container = container,
    };
}

/// 结束组件外层容器。
/// 调用方应使用 defer，在所有内部控件和嵌套容器之后关闭这个组件。
pub fn end(self: Self) void {
    self.container.end();
}
