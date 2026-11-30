const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const logger = b.dependency("logger", .{});
    const clap = b.dependency("clap", .{});
    const glob = b.dependency("libglob", .{});
    const prettytable = b.dependency("prettytable", .{});
    const nanoui = b.dependency("nanoui", .{});

    const mod = b.addModule("GTA_Validator", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
    });

    mod.addImport("clap", clap.module("clap"));
    mod.addImport("libglob", glob.module("libglob"));
    mod.addImport("prettytable", prettytable.module("prettytable"));
    mod.addImport("nanoui", nanoui.module("nanoui"));

    const exe = b.addExecutable(.{
        .name = "GTA_Validator",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "GTA_Validator", .module = mod },
            },
        }),
    });

    exe.root_module.addImport("logger", logger.module("logger"));

    b.installArtifact(exe);

    const run_step = b.step("run", "Run the app");
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    // 测试入口位于 tests/，只导入公开模块，避免测试代码混入 src 生产源码。
    const test_module = b.createModule(.{
        .root_source_file = b.path("tests/root_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "GTA_Validator", .module = mod },
            .{ .name = "libglob", .module = glob.module("libglob") },
        },
    });
    const test_exe = b.addTest(.{ .root_module = test_module });
    const run_tests = b.addRunArtifact(test_exe);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_tests.step);
}
