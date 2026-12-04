const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const validator = @import("../validator.zig");
const shared = @import("shared.zig");
const resources = @import("gui_resources");
const Self = @This();

/// 表格固定列宽和每行间距；路径列是唯一随窗口变化的轨道。
const KIND_WIDTH: f32 = 150;
const SEVERITY_WIDTH: f32 = 100;
const COLUMN_GAP: f32 = 8;
const MIN_PATH_WIDTH: f32 = 200;
const TABLE_PADDING: f32 = 20;

/// Reporter 窗口状态只持有应用对象和报告指针，不复制或释放报告中的字符串。
app: *nanoui.App,
report: *validator.ReportType,

/// 创建长期存在的窗口状态；实际窗口关闭不会释放这份状态，调用方仍由 Veonida 持有。
pub fn init(app: *nanoui.App, report: *validator.ReportType) Self {
    return .{ .app = app, .report = report };
}

/// 以独立窗口展示最近一次验证报告；窗口宽度能容纳路径、类型和严重级别三列。
pub fn open(self: *Self) !void {
    std.log.info("Starting reporter GUI...", .{});

    _ = try self.app.newWindow(.{
        .title = "Veonida - 验证报告",
        .content = .{ .view = .init(self, Self.view) },
        .width = 760,
        .height = 480,
        .icon = resources.app_icon,
        .resizable = true,
    });
}

/// 按 CLI 的三列顺序绘制表头和全部验证结果；固定最大高度让大量结果可纵向滚动。
pub fn view(self: *Self, c: *ui.Context) void {
    const col = ui.div(c).column().sizeFull().gap(8).p(10).bg(shared.COLOR_BG_PRIMIARY);
    defer col.end();

    ui.text(c, "验证报告", .{});

    self.report.sortResults();

    if (self.report.results.items.len == 0) {
        ui.text(c, "没有验证结果", .{});
        return;
    }

    // 外层表格复用主界面的卡片配色和间距：圆角、暖色背景、统一边框共同构成独立内容面板。
    // 卡片只负责承载固定表头和可滚动表体，滚动状态仍限定在内部表体容器中。
    const table = ui.div(c)
        .column()
        .wFull()
        .grow()
        .clip()
        .p(shared.PADDING_SECONDARY)
        .bg(shared.COLOR_BG_SECONDARY)
        .rounded(shared.RADIUS_PRIMARY)
        .border(shared.COLOR_CARD_BORDER);
    defer table.end();

    // 表头不进入滚动容器，因此纵向滚动 issue 时表头始终停留在原位。
    drawRow(c, "路径", "类型", "严重性", true);

    // 表体占据表格剩余高度，滚动时不会移动上方表头。
    const body = ui.div(c).column().wFull().grow().scrollY().clip();
    defer body.end();

    for (self.report.results.items, 0..) |result, index| {
        _ = ui.keyInt(c, @intCast(index + 1));
        drawResultRow(c, result);
    }
}

/// 每一行采用固定比例布局，使表格列宽稳定且不会因最长路径而撑宽窗口。
fn drawResultRow(c: *ui.Context, result: validator.ValidationResult) void {
    const row = ui.div(c).row().wFull().gap(8).py(5);
    defer row.end();

    drawFixedCell(c, result.path, pathWidth(c));
    drawCell(c, result.kind.zhName(), 150, false);

    const severity = result.severity.zhName();
    const color: ui.Color = if (result.severity == .fatal)
        .{ .r = 0.75, .g = 0.12, .b = 0.12, .a = 1.0 }
    else if (result.severity == .passed)
        .{ .r = 0.12, .g = 0.55, .b = 0.28, .a = 1.0 }
    else
        .{ .r = 0.75, .g = 0.45, .b = 0.05, .a = 1.0 };
    drawColoredCell(c, severity, 100, color);
}

/// 表头复用普通行布局，并以加粗文本区分字段名称。
fn drawRow(c: *ui.Context, path: []const u8, kind: []const u8, severity: []const u8, _: bool) void {
    const row = ui.div(c).row().wFull().gap(8).py(6);
    defer row.end();

    drawFixedCell(c, path, pathWidth(c));
    drawCell(c, kind, 150, true);
    drawCell(c, severity, 100, true);
}

/// 路径列宽由窗口、卡片内边距和固定列统一计算；窄窗口保留最小宽度，避免各行轨道漂移。
fn pathWidth(c: *ui.Context) f32 {
    const available = c.size.w - TABLE_PADDING - shared.PADDING_SECONDARY * 2;
    return @max(MIN_PATH_WIDTH, available - KIND_WIDTH - SEVERITY_WIDTH - COLUMN_GAP * 2);
}

fn drawFixedCell(c: *ui.Context, text: []const u8, width: f32) void {
    const cell = ui.div(c).w(width).h(20).itemsStart().clip();
    defer cell.end();
    ui.text(c, text, .{});
}

/// 普通文本格只设置固定宽度和内部裁剪，过长路径不会改变表格宽度。
fn drawCell(c: *ui.Context, text: []const u8, width: f32, _: bool) void {
    const cell = ui.div(c).w(width).h(20).itemsStart().clip();
    defer cell.end();
    ui.text(c, text, .{});
}

/// 严重级别使用主题外的警示色，让 fatal 和 non_fatal 在行中能快速区分。
fn drawColoredCell(c: *ui.Context, text: []const u8, width: f32, color: ui.Color) void {
    const cell = ui.div(c).w(width).h(20).itemsCenter();
    defer cell.end();
    ui.text(c, text, .{ .color = color });
}
