// 统一导入各模块的外部测试，避免被编译进 src 生产源码。
// 新增测试模块时，在这里建立一条导入即可由 zig build test 自动发现。
const manifest_tests = @import("manifest_test.zig");
const merkle_tests = @import("merkle_root_test.zig");
const relative_tests = @import("relative_path_test.zig");
const scanner_tests = @import("scanner_test.zig");
const validator_tests = @import("validator_test.zig");
const update_checker_tests = @import("update_checker_test.zig");

comptime {
    _ = manifest_tests;
    _ = merkle_tests;
    _ = relative_tests;
    _ = scanner_tests;
    _ = validator_tests;
    _ = update_checker_tests;
}
