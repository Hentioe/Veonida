const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const pt = @import("prettytable");
const Self = @This();

pub const IssueKind = enum {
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

    /// 根据验证规则判断条目是致命差异还是可继续报告的非致命差异。
    pub fn severity(self: IssueKind) IssueSeverity {
        return switch (self) {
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

/// issue 的严重级别用于区分致命验证失败和可汇总的目录/条目差异。
pub const IssueSeverity = enum {
    /// 可以继续汇总报告的差异。
    non_fatal,
    /// 导致验证结果无效的差异。
    fatal,
};

/// 单条验证结果保存规范化路径；链接目标变化同时保存期望值和实际值。
pub const Issue = struct {
    kind: IssueKind,
    severity: IssueSeverity,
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

/// 验证报告由独立分配的字符串组成，可以脱离清单和目录遍历的生命周期。
issues: std.ArrayList(Issue),

/// 逐一释放 issue 对象引用的路径文本、期望目标和实际目标，再释放数组本体。
pub fn deinit(self: *Self, allocator: Allocator) void {
    for (self.issues.items) |issue| {
        allocator.free(issue.path);
        if (issue.expected) |expected| allocator.free(expected);
        if (issue.actual) |actual| allocator.free(actual);
    }
    self.issues.deinit(allocator);
}

/// 逐一遍历 issue，返回无差异、仅非致命差异或包含致命差异三种状态。
pub fn status(self: *const Self) Status {
    if (self.issues.items.len == 0) return .valid;

    for (self.issues.items) |issue| {
        if (issue.severity == .fatal) return .invalid;
    }
    return .non_fatal;
}

/// 打印前原地调整 issue 顺序，只影响表格展示，不改变报告状态或条目所有权。
pub fn printTable(self: *Self, io: Io, gpa: Allocator) !void {
    if (self.issues.items.len == 0) return;
    var table = pt.Table.init(gpa);
    defer table.deinit();

    table.setFormat(pt.FORMAT_BORDERS_ONLY);
    try table.setTitle(&.{ "Path", "Kind", "Severity" });
    self.sortIssues();
    for (self.issues.items) |issue| {
        try table.addRow(&.{
            issue.path,
            @tagName(issue.kind),
            @tagName(issue.severity),
        });
    }

    try table.printStdout(io);
}

/// 致命 issue 排在前面，非致命 issue 排在后面；排序不改变条目所有权。
pub fn sortIssues(self: *Self) void {
    std.mem.sort(Issue, self.issues.items, {}, compareIssues);
}

/// 致命条目优先；枚举比较将非致命差异自然放到致命差异之后。
fn compareIssues(_: void, left: Issue, right: Issue) bool {
    if (left.severity == right.severity) return false;
    return left.severity == .fatal;
}

/// 文本复制到独立缓冲区；errdefer 会释放已成功分配的字段，避免悬空指针。
pub fn appendIssue(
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

    try report.issues.append(allocator, .{
        .kind = kind,
        .severity = kind.severity(),
        .path = owned_path,
        .expected = owned_expected,
        .actual = owned_actual,
    });
}
