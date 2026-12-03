const nanoui = @import("nanoui");
const ui = nanoui.ui;
const shared = @import("../shared.zig");

// 进度网格组件
pub fn view(c: *ui.Context, progress_percent: u8) void {
    // 卡片提供固定内边距、浅色纯色背景和圆角，使进度网格拥有独立视觉边界。
    const card = ui.div(c)
        .column()
        .p(shared.PADDING_SECONDARY)
        .bg(shared.COLOR_BG_SECONDARY)
        .rounded(shared.RADIUS_PRIMARY)
        .border(shared.COLOR_CARD_BORDER)
        .justifyCenter()
        .sizeFull();
    defer card.end();

    const grid = ui.div(c).column().gap(shared.GRID_GAP).wFull();
    defer grid.end();

    const filled = @min(progress_percent, shared.GRID_CELL_COUNT);
    for (0..shared.GRID_ROWS) |row| {
        // 保持整行全宽，并用 space-between 将剩余宽度均匀分配到格子之间，使左右格子贴近卡片内边缘。
        const row_div = ui.div(c).row().wFull().justifyBetween();
        defer row_div.end();

        for (0..shared.GRID_COLUMNS) |column| {
            const cell_index = row * shared.GRID_COLUMNS + column;
            // 顺序点亮网格；偏白浅灰表示未完成，柔和浅绿表示已经完成。
            const cell_color = if (cell_index < filled)
                shared.COLOR_GRID_GREEN
            else
                shared.COLOR_GRID_INCOMPLETE;
            // 小方块本身同样使用圆角，使它看起来像精致的分段进度指示器。
            ui.div(c).size(shared.GRID_CELL_SIZE, shared.GRID_CELL_SIZE).rounded(shared.GRID_CELL_RADIUS).bg(cell_color).end();
        }
    }
}
