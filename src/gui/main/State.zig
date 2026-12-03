none,
validating,
report: validator.ReportStatus,
err: []const u8,

pub fn text(state: *const State) []const u8 {
    return switch (state.*) {
        .none => "等待验证",
        .validating => "正在验证，请等待…",
        .err => |msg| msg,
        .report => |status| switch (status) {
            .valid => "验证已通过",
            .non_fatal => "发现非致命问题",
            .invalid => "验证未通过",
        },
    };
}

pub fn color(state: *const State) ui.Color {
    return switch (state.*) {
        .none => shared.COLOR_TEXT_PRIMARY,
        .validating => shared.COLOR_BLUE,
        .err => shared.COLOR_RED,
        .report => |status| switch (status) {
            .valid => shared.COLOR_GREEN,
            .non_fatal => shared.COLOR_ORANGE,
            .invalid => shared.COLOR_RED,
        },
    };
}
