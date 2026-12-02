const nanoui = @import("nanoui");
const ui = nanoui.ui;
const kit = nanoui.kit;
const shared = @import("shared.zig");

/// 状态横幅的交互选项。
/// 保持横幅默认静态不响应指针；只有明确设置 clickable 后才注册 nanoui 控件交互。
/// tooltip 则由 nanoui 管理悬停提示的生命周期，不要求调用方提供控件身份。
pub const Options = struct {
    clickable: bool = false,
    tooltip: []const u8 = "",
};

/// 绘制状态横幅，并返回本帧是否被点击。
/// nanoui 当前的 statusIcon 将 .info 和 .danger 映射到了两个未注册的图标名，
/// 因此这里直接使用图标表中确定存在的名称，避免告警行漏掉图标。
/// 返回值只表达一帧中的交互；业务动作仍应由调用方当前状态决定，不应封装进组件。
pub fn draw(c: *ui.Context, status: kit.Status, title: []const u8, description: []const u8, opts: Options) bool {
    const icon: []const u8 = switch (status) {
        .neutral, .info => "info.circle",
        .success => "checkmark.circle.fill",
        .warning => "exclamationmark.triangle.fill",
        .danger => "xmark.octagon",
    };
    const tokens = kit.tokens(c);
    const color = kit.statusColor(tokens, status);

    var alert = ui.div(c).row().wFull().gap(10).itemsStart().p(12).bg(color.alpha(0.08)).border(color.alpha(0.35)).rounded(shared.RADIUS_PRIMARY / 2);
    if (opts.clickable) alert = alert.control().hover(color.alpha(0.12));
    if (opts.tooltip.len > 0) alert = alert.tooltip(opts.tooltip, .{});
    defer alert.end();

    ui.icon(c, icon, .{ .size = 15, .color = color });
    const body = ui.div(c).column().grow().gap(3);
    defer body.end();
    if (title.len > 0) ui.text(c, title, .{ .size = 13, .weight = .semibold, .color = tokens.foreground });
    if (description.len > 0) ui.text(c, description, .{ .size = 12.5, .color = tokens.muted, .wrap = true });

    // 静态横幅不注册交互，因此始终返回 false；可点击横幅通过 nanoui 原生交互链返回点击帧。
    return if (opts.clickable) alert.clicked() else false;
}
