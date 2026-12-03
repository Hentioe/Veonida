const nanoui = @import("nanoui");
const ui = nanoui.ui;

pub const WINDOW_WIDTH = 425;
pub const WINDOW_HEIGHT = 730;
pub const RADIUS_PRIMARY = 8;
pub const PADDING = 15;
pub const PADDING_SECONDARY = 10;
pub const GAP_PRIMARY = 8;
pub const GRID_ROWS = 5;
pub const GRID_COLUMNS = 20;
pub const GRID_CELL_COUNT = GRID_ROWS * GRID_COLUMNS;
pub const GRID_CELL_SIZE = 14;
pub const GRID_CELL_RADIUS = 3;
// 卡片内部可用宽度为 360 像素，20 个格子占 280 像素；剩余宽度平均分给 19 条横向缝隙。
pub const GRID_GAP: f32 = @as(f32, WINDOW_WIDTH - PADDING * 2 - PADDING_SECONDARY * 2 - GRID_COLUMNS * GRID_CELL_SIZE) / (GRID_COLUMNS - 1);

// -- 颜色常量 --
pub const COLOR_THEME_SURFACE: ui.Color = .{ .r = 0.9882, .g = 0.9765, .b = 0.9529, .a = 1.0 }; // 近暖白但仍不刺眼
pub const COLOR_TEXT_PRIMARY: ui.Color = .{ .r = 0.1, .g = 0.1, .b = 0.1, .a = 1.0 };
pub const COLOR_TEXT_LABEL: ui.Color = .{ .r = 0.3, .g = 0.3, .b = 0.3, .a = 1.0 };
pub const COLOR_ICON_LINK: ui.Color = .{ .r = 0.6, .g = 0.6, .b = 0.6, .a = 1.0 };
pub const COLOR_BG_PRIMIARY: ui.Color = .{ .r = 0.9451, .g = 0.9255, .b = 0.8863, .a = 1.0 };
pub const COLOR_BG_SECONDARY: ui.Color = .{ .r = 1.0, .g = 0.9765, .b = 0.9098, .a = 1.0 };
pub const COLOR_CARD_BORDER: ui.Color = .{ .r = 0.8392, .g = 0.7882, .b = 0.7216, .a = 0.30 };
pub const COLOR_BLUE: ui.Color = .{ .r = 0.0, .g = 0.5, .b = 1.0, .a = 1.0 };
pub const COLOR_GREEN: ui.Color = .{ .r = 0.0, .g = 0.5, .b = 0.0, .a = 1.0 };
pub const COLOR_RED: ui.Color = .{ .r = 1.0, .g = 0.0, .b = 0.0, .a = 1.0 };
pub const COLOR_WHITE: ui.Color = .{ .r = 1.0, .g = 1.0, .b = 1.0, .a = 1.0 };
pub const COLOR_ORANGE: ui.Color = .{ .r = 1.0, .g = 0.65, .b = 0.0, .a = 1.0 };
pub const COLOR_GRID_GREEN: ui.Color = .{ .r = 0.56, .g = 0.76, .b = 0.62, .a = 1.0 };
pub const COLOR_GRID_INCOMPLETE: ui.Color = .{ .r = 0.94, .g = 0.94, .b = 0.92, .a = 1.0 };
pub const COLOR_GRID_TRANSPARENT: ui.Color = .{ .r = 1.0, .g = 1.0, .b = 1.0, .a = 0.42 };
pub const COLOR_GRID_CARD: ui.Color = .{ .r = 0.94, .g = 0.92, .b = 0.84, .a = 1.0 };
