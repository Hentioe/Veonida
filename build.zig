const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const logger = b.dependency("logger", .{});
    const clap = b.dependency("clap", .{});
    const glob = b.dependency("libglob", .{});

    const mod = b.addModule("GTA_Validator", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
    });

    mod.addImport("clap", clap.module("clap"));
    mod.addImport("libglob", glob.module("libglob"));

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

    const mod_tests = b.addTest(.{
        .root_module = mod,
    });
    const run_mod_tests = b.addRunArtifact(mod_tests);

    const exe_tests = b.addTest(.{
        .root_module = exe.root_module,
    });
    const run_exe_tests = b.addRunArtifact(exe_tests);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_mod_tests.step);
    test_step.dependOn(&run_exe_tests.step);
}
