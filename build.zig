const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const logger = b.dependency("logger", .{});
    const clap = b.dependency("clap", .{});
    const glob = b.dependency("libglob", .{});
    const prettytable = b.dependency("prettytable", .{});
    const nanoui = b.dependency("nanoui", .{});

    const mod = b.addModule("veonida", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
    });

    mod.addImport("clap", clap.module("clap"));
    mod.addImport("libglob", glob.module("libglob"));
    mod.addImport("prettytable", prettytable.module("prettytable"));
    mod.addImport("nanoui", nanoui.module("nanoui"));

    // 构建选项让同一份 main.zig 能在编译期只保留 CLI 或 GUI 入口。
    // 这样 GUI 不会继承 CLI 参数解析，Windows GUI 也不会获得控制台子系统。
    const cli_options = b.addOptions();
    cli_options.addOption(bool, "gui", false);
    const cli_exe = b.addExecutable(.{
        .name = "veonida-cli",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "veonida", .module = mod },
                .{ .name = "build_options", .module = cli_options.createModule() },
            },
        }),
    });
    cli_exe.subsystem = .console;
    cli_exe.root_module.addImport("logger", logger.module("logger"));
    b.installArtifact(cli_exe);

    const gui_options = b.addOptions();
    gui_options.addOption(bool, "gui", true);
    const gui_exe = b.addExecutable(.{
        .name = "veonida-gui",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "veonida", .module = mod },
                .{ .name = "build_options", .module = gui_options.createModule() },
            },
        }),
    });
    gui_exe.root_module.addImport("logger", logger.module("logger"));
    gui_exe.root_module.addWin32ResourceFile(.{ .file = b.path("res/app.rc") });
    gui_exe.subsystem = .windows;
    b.installArtifact(gui_exe);

    addRunSteps(b, cli_exe, gui_exe);

    // 测试入口位于 tests/，只导入公开模块，避免测试代码混入 src 生产源码。
    const test_module = b.createModule(.{
        .root_source_file = b.path("tests/root_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "veonida", .module = mod },
            .{ .name = "libglob", .module = glob.module("libglob") },
        },
    });
    const test_exe = b.addTest(.{ .root_module = test_module });
    const run_tests = b.addRunArtifact(test_exe);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_tests.step);
}

/// 为两个可执行文件分别注册运行入口，避免 run 歧义地同时启动二者。
fn addRunSteps(
    b: *std.Build,
    cli_exe: *std.Build.Step.Compile,
    gui_exe: *std.Build.Step.Compile,
) void {
    const run_cli = b.step("run-cli", "Run the CLI app");
    const run_cli_cmd = b.addRunArtifact(cli_exe);
    run_cli.dependOn(&run_cli_cmd.step);
    run_cli_cmd.step.dependOn(b.getInstallStep());
    run_cli_cmd.addPassthruArgs();

    const run_gui = b.step("run", "Run the GUI app");
    const run_gui_cmd = b.addRunArtifact(gui_exe);
    run_gui.dependOn(&run_gui_cmd.step);
    run_gui_cmd.step.dependOn(b.getInstallStep());
    run_gui_cmd.addPassthruArgs();
}
