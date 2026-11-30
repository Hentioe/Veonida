const nanoui = @import("nanoui");
const ui = nanoui.ui;
const kit = nanoui.kit;
const consts = @import("consts.zig");

/// 绘制状态横幅。
/// nanoui 当前的 statusIcon 将 .info 和 .danger 映射到了两个未注册的图标名，
/// 因此这里直接使用图标表中确定存在的名称，避免告警行漏掉图标。
pub fn draw(c: *ui.Context, status: kit.Status, title: []const u8, description: []const u8) void {
    const icon: []const u8 = switch (status) {
        .neutral, .info => "info.circle",
        .success => "checkmark.circle.fill",
        .warning => "exclamationmark.triangle.fill",
        .danger => "xmark.octagon",
    };
    const tokens = kit.tokens(c);
    const color = kit.statusColor(tokens, status);

    const alert = ui.div(c).row().wFull().gap(10).itemsStart().p(12).bg(color.alpha(0.08)).border(color.alpha(0.35)).rounded(consts.RADIUS_PRIMARY / 2);
    defer alert.end();

    ui.icon(c, icon, .{ .size = 15, .color = color });
    const body = ui.div(c).column().grow().gap(3);
    defer body.end();
    if (title.len > 0) ui.text(c, title, .{ .size = 13, .weight = .semibold, .color = tokens.foreground });
    if (description.len > 0) ui.text(c, description, .{ .size = 12.5, .color = tokens.muted, .wrap = true });
}
