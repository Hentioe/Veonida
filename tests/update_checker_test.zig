const std = @import("std");
const update_checker = @import("veonida").update_checker;

// 相同字符串表示没有更新。
test "update checker rejects identical tag" {
    try std.testing.expect(!update_checker.isNewerVersion("1.2.3", "1.2.3"));
}

// 不同字符串表示有更新，不进行大小或格式比较。
test "update checker accepts different tag" {
    try std.testing.expect(update_checker.isNewerVersion("1.2.3", "1.2.4"));
}

// GitHub tag 与构建版本只允许首字符 v 的差异，不影响是否更新。
test "update checker ignores v prefix for equality" {
    try std.testing.expect(!update_checker.isNewerVersion("v1.2.3", "1.2.3"));
    try std.testing.expect(!update_checker.isNewerVersion("1.2.3", "v1.2.3"));
}
