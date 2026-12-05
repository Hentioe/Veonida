const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const validator = @import("../validator.zig");
const shared = @import("shared.zig");

/// 工作状态组件负责把验证快照和耗时组合成统计行与时间行。
/// 组件不持有验证线程状态，只接收已经切换到主线程的只读快照。
pub fn draw(c: *ui.Context, info: validator.ProgressInfo, elapsed_milliseconds: i64) void {
    const column = ui.div(c).column().itemsCenter().gap(8).wFull();
    defer column.end();

    drawMetrics(c, info);
    drawFooter(c, info, elapsed_milliseconds);
}

/// 中间统计行固定展示一致、已修改、缺失和其它四个相同结构的格子。
/// 清单总数只在底部的已验证进度文本中作为分母使用，不再占用并列格子。
fn drawMetrics(c: *ui.Context, info: validator.ProgressInfo) void {
    const row = ui.div(c).row().wFull().justifyBetween().gap(4);
    defer row.end();

    drawMetric(c, "一致", info.consistent_files, .{ .r = 0.0, .g = 0.35, .b = 0.0, .a = 1.0 });
    drawMetric(c, "已修改", info.modified_files, .{ .r = 0.75, .g = 0.12, .b = 0.12, .a = 1.0 });
    drawMetric(c, "缺失", info.missing_files, .{ .r = 0.75, .g = 0.42, .b = 0.05, .a = 1.0 });
    drawMetric(c, "其它", info.other_files, .{ .r = 0.35, .g = 0.35, .b = 0.35, .a = 1.0 });
}

/// 每个统计格都有相同宽度；标题统一使用 label 色，数值为零时使用深灰，正数时使用指标对应的深色。
fn drawMetric(c: *ui.Context, title: []const u8, value: usize, positive_color: ui.Color) void {
    const cell = ui.div(c).column().itemsCenter().gap(2).w(82);
    defer cell.end();

    const value_color = if (value == 0) shared.COLOR_TEXT_PRIMARY else positive_color;
    ui.textf(c, .{ .size = 18, .color = value_color }, "{d}", .{value});
    ui.text(c, title, .{ .size = 12, .weight = .semibold, .color = shared.COLOR_TEXT_LABEL });
}

/// 底部只使用一行文本，同时展示已验证进度和耗时；四项计数之和表示已经完成处理的普通文件数。
fn drawFooter(c: *ui.Context, info: validator.ProgressInfo, elapsed_milliseconds: i64) void {
    var elapsed_buffer: [64]u8 = undefined;
    const elapsed_text = elapsedText(&elapsed_buffer, elapsed_milliseconds);

    var footer_buffer: [128]u8 = undefined;
    const verified = info.consistent_files + info.modified_files + info.missing_files + info.other_files;
    const footer_text = std.fmt.bufPrint(
        &footer_buffer,
        "已验证 {d}/{d} 个文件，{s}",
        .{ verified, info.total_files, elapsed_text },
    ) catch "已验证 --";

    ui.text(c, footer_text, .{ .size = 12, .color = shared.COLOR_TEXT_LABEL });
}

/// 把已完成或正在进行的耗时格式化为统一文本；调用方始终传入由主线程派生的有效毫秒数。
fn elapsedText(buffer: *[64]u8, elapsed_milliseconds: i64) []const u8 {
    const elapsed = elapsed_milliseconds;
    const milliseconds: u64 = @intCast(@max(elapsed, 0));

    if (milliseconds < 1_000) {
        return std.fmt.bufPrint(buffer, "用时 {d} 毫秒", .{milliseconds}) catch "用时 --";
    }

    const seconds = milliseconds / 1_000;
    if (seconds < 60) {
        return std.fmt.bufPrint(buffer, "用时 {d} 秒", .{seconds}) catch "用时 --";
    }

    const minutes = seconds / 60;
    const remaining_seconds = seconds % 60;
    return std.fmt.bufPrint(buffer, "用时 {d} 分 {d} 秒", .{ minutes, remaining_seconds }) catch "用时 --";
}
