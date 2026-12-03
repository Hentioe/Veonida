const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const pt = @import("prettytable");
const Self = @This();

pub const ResultKind = enum {
    /// 文件验证通过，尺寸和摘要均与清单一致。
    file_matched,
    /// 目录存在且类型与清单一致。
    dir_matched,
    /// 符号链接存在且目标与清单一致。
    symlink_matched,
    /// 文件缺失。
    file_missing,
    /// 文件新增。
    file_added,
    /// 文件大小不一致。
    file_size_mismatch,
    /// 文件摘要不一致。
    file_hash_mismatch,
    /// 文件类型变化。
    file_type_changed,
    /// 目录缺失。
    dir_missing,
    /// 目录新增。
    dir_added,
    /// 符号链接缺失。
    symlink_missing,
    /// 符号链接新增。
    symlink_added,
    /// 符号链接类型变化。
    symlink_type_changed,
    /// 链接目标变化。
    link_target_changed,
    /// 读取错误。
    read_error,

    /// 将原始枚举 tag 映射为中文展示名称，为后续国际化保留稳定的枚举键。
    pub fn zhName(self: ResultKind) []const u8 {
        return switch (self) {
            .file_matched => "文件匹配",
            .dir_matched => "目录匹配",
            .symlink_matched => "链接匹配",
            .file_missing => "文件缺失",
            .file_added => "文件新增",
            .file_size_mismatch => "大小不一致",
            .file_hash_mismatch => "摘要不一致",
            .file_type_changed => "类型变化",
            .dir_missing => "目录缺失",
            .dir_added => "目录新增",
            .symlink_missing => "链接缺失",
            .symlink_added => "链接新增",
            .symlink_type_changed => "链接类型变化",
            .link_target_changed => "链接目标变化",
            .read_error => "读取错误",
        };
    }

    /// 根据验证规则判断条目是致命差异还是可继续报告的非致命差异。
    pub fn severity(self: ResultKind) ResultSeverity {
        return switch (self) {
            .file_matched,
            .dir_matched,
            .symlink_matched,
            => .passed,

            .file_size_mismatch,
            .file_hash_mismatch,
            .file_type_changed,
            .symlink_type_changed,
            .read_error,
            => .fatal,

            .file_missing,
            .file_added,
            .dir_missing,
            .dir_added,
            .symlink_missing,
            .symlink_added,
            .link_target_changed,
            => .non_fatal,
        };
    }
};

/// 验证条目的中性严重级别，同时表达通过、可汇总差异和致命差异。
pub const ResultSeverity = enum {
    /// 条目已通过对应验证规则。
    passed,
    /// 可以继续汇总报告的差异。
    non_fatal,
    /// 导致验证结果无效的差异。
    fatal,

    /// 将原始严重性 tag 映射为中文展示名称，后续语言切换可复用同一枚举键。
    pub fn zhName(self: ResultSeverity) []const u8 {
        return switch (self) {
            .passed => "已通过",
            .non_fatal => "非致命",
            .fatal => "致命",
        };
    }
};

/// 单条验证结果保存规范化路径；链接目标变化同时保存期望值和实际值。
pub const ValidationResult = struct {
    kind: ResultKind,
    severity: ResultSeverity,
    path: []const u8,
    expected: ?[]const u8 = null,
    actual: ?[]const u8 = null,
};

/// 报告状态由遍历所有 issue 得出：没有差异、只有非致命差异或包含致命差异。
pub const Status = enum {
    /// 未发现任何 issue。
    valid,
    /// 存在 issue，但均为非致命差异。
    non_fatal,
    /// 至少存在一个致命差异。
    invalid,
};

/// 验证报告保存通过项和差异项，全部由独立分配的字符串组成。
results: std.ArrayList(ValidationResult),

// 保留旧公开名，避免外部调用方在重构期无法编译；新增代码应使用 ValidationResult。
pub const IssueKind = ResultKind;
pub const IssueSeverity = ResultSeverity;
pub const Issue = ValidationResult;

/// 逐一释放验证结果引用的路径文本、期望目标和实际目标，再释放数组本体。
pub fn deinit(self: *Self, allocator: Allocator) void {
    for (self.results.items) |result| {
        allocator.free(result.path);
        if (result.expected) |expected| allocator.free(expected);
        if (result.actual) |actual| allocator.free(actual);
    }
    self.results.deinit(allocator);
}

/// 遍历全部验证结果：没有条目或只有通过项为 valid，有非致命差异为 non_fatal，含致命差异为 invalid。
pub fn status(self: *const Self) Status {
    var saw_difference = false;
    for (self.results.items) |result| {
        if (result.severity == .fatal) return .invalid;
        if (result.severity == .non_fatal) saw_difference = true;
    }
    return if (saw_difference) .non_fatal else .valid;
}

/// 打印前原地调整验证结果顺序，只影响表格展示，不改变报告状态或条目所有权。
pub fn printTable(self: *Self, io: Io, gpa: Allocator) !void {
    if (self.results.items.len == 0) return;
    var table = pt.Table.init(gpa);
    defer table.deinit();

    table.setFormat(pt.FORMAT_BORDERS_ONLY);
    try table.setTitle(&.{ "路径", "类型", "严重性" });
    self.sortResults();
    for (self.results.items) |result| {
        try table.addRow(&.{
            result.path,
            result.kind.zhName(),
            result.severity.zhName(),
        });
    }

    try table.printStdout(io);
}

/// 致命差异、可汇总差异和通过项依次排列；排序不改变条目所有权。
pub fn sortResults(self: *Self) void {
    std.mem.sort(ValidationResult, self.results.items, {}, compareResults);
}

// 兼容旧排序入口；内部统一按中性验证结果排序。
pub fn sortIssues(self: *Self) void {
    self.sortResults();
}

/// 排序顺序为致命、非致命、通过，便于用户优先发现需要处理的差异。
fn compareResults(_: void, left: ValidationResult, right: ValidationResult) bool {
    if (left.severity == right.severity) return false;
    return left.severity == .fatal or
        (left.severity == .non_fatal and right.severity == .passed);
}

/// 文本复制到独立缓冲区；errdefer 会释放已成功分配的字段，避免悬空指针。
pub fn appendResult(
    report: *Self,
    allocator: Allocator,
    kind: IssueKind,
    path: []const u8,
    expected: ?[]const u8,
    actual: ?[]const u8,
) Allocator.Error!void {
    // 路径、期望值和实际值分别复制，是为了让报告脱离清单和观察快照后仍能安全读取。
    const owned_path = try allocator.dupe(u8, path);
    errdefer allocator.free(owned_path);

    const owned_expected = if (expected) |text|
        try allocator.dupe(u8, text)
    else
        null;
    errdefer if (owned_expected) |text| allocator.free(text);

    const owned_actual = if (actual) |text|
        try allocator.dupe(u8, text)
    else
        null;
    errdefer if (owned_actual) |text| allocator.free(text);

    try report.results.append(allocator, .{
        .kind = kind,
        .severity = kind.severity(),
        .path = owned_path,
        .expected = owned_expected,
        .actual = owned_actual,
    });
}

// 兼容旧追加入口；新调用应使用 appendResult。
pub fn appendIssue(
    report: *Self,
    allocator: Allocator,
    kind: ResultKind,
    path: []const u8,
    expected: ?[]const u8,
    actual: ?[]const u8,
) Allocator.Error!void {
    try report.appendResult(allocator, kind, path, expected, actual);
}

// 旧字段别名；报告迁移完成后可在外部调用方调整。
pub fn hasIssues(self: *const Self) bool {
    for (self.results.items) |result| {
        if (result.severity != .passed) return true;
    }
    return false;
}
