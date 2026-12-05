const nanoui = @import("nanoui");
const ui = nanoui.ui;
const shared = @import("../shared.zig");
const validator = @import("../../validator.zig");
const Main = @import("../Main.zig");
const Self = @This();

pub const Context = struct {
    ui_content: *Main,
    ui_context: *ui.Context,
    info: validator.ProgressInfo,
};

// GUI 主线程持有普通快照；验证线程不会读取或写入这些字段，只把快照提交到主线程队列。
info: validator.ProgressInfo = .{
    .consistent_files = 0,
    .modified_files = 0,
    .missing_files = 0,
    .other_files = 0,
    .total_files = 0,
},

pub fn reset(self: *Self) void {
    self.info = .{
        .consistent_files = 0,
        .modified_files = 0,
        .missing_files = 0,
        .other_files = 0,
        .total_files = 0,
    };
}

pub fn store(self: *Self, info: validator.ProgressInfo) void {
    self.info = info;
}

pub fn gridFilled(self: *const Self) u8 {
    return progressPercent(self.info);
}

// 获取归一化的进度
pub fn normalized(self: *const Self) f32 {
    if (self.info.total_files == 0) return 0.0;
    const completed = self.info.consistent_files + self.info.modified_files + self.info.missing_files + self.info.other_files;
    return @as(f32, @floatFromInt(completed)) / @as(f32, @floatFromInt(self.info.total_files));
}

/// 根据完整进度快照换算网格格子数；百分比只保留为 UI 展示的派生值，不存储为重复状态。
fn progressPercent(info: validator.ProgressInfo) u8 {
    const completed = info.consistent_files + info.modified_files + info.missing_files + info.other_files;
    if (info.total_files == 0) return 0;
    const filled = (completed * shared.GRID_CELL_COUNT) / info.total_files;
    return @as(u8, @intCast(@min(filled, shared.GRID_CELL_COUNT)));
}
