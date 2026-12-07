const std = @import("std");
const zon = @import("build.zig.zon");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const logger = b.dependency("logger", .{});
    const clap = b.dependency("clap", .{});
    const glob = b.dependency("libglob", .{});
    const prettytable = b.dependency("prettytable", .{});
    const nanoui = b.dependency("nanoui", .{});
    const zaudio = b.dependency("zaudio", .{ .target = target, .ogg = true });

    const options = b.addOptions();
    options.addOption([]const u8, "version", zon.version); // 在选项中注入版本

    const mod = b.addModule("veonida", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
    });

    mod.addImport("clap", clap.module("clap"));
    mod.addImport("libglob", glob.module("libglob"));
    mod.addImport("prettytable", prettytable.module("prettytable"));

    // 添加构建选项到模块
    mod.addOptions("build_options", options);

    // CLI 和 GUI 使用各自独立的入口模块，避免共享入口把 GUI 导入图带入 CLI。
    const cli_exe = b.addExecutable(.{
        .name = "veonida-cli",
        .root_module = b.createModule(.{
            // CLI 入口使用专用文件名，不能再继续伪装成项目唯一的 main.zig。
            .root_source_file = b.path("src/cli_main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "veonida", .module = mod },
            },
        }),
    });
    cli_exe.subsystem = .console;
    cli_exe.root_module.addImport("logger", logger.module("logger"));
    b.installArtifact(cli_exe);

    // app.ico 和资源入口只属于 GUI 模块图，CLI 的 veonida 模块不会引用它们。
    const gui_resources = b.createModule(.{
        .root_source_file = b.path("src/gui/resources.zig"),
        .target = target,
        .optimize = optimize,
    });
    gui_resources.addAnonymousImport("app_ico", .{
        .root_source_file = b.path("res/app.ico"),
    });
    gui_resources.addAnonymousImport("alert_ogg", .{
        .root_source_file = b.path("res/alert.ogg"),
    });
    gui_resources.addAnonymousImport("invalid_ogg", .{
        .root_source_file = b.path("res/invalid.ogg"),
    });

    const gui_mod = b.createModule(.{
        .root_source_file = b.path("src/gui.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "nanoui", .module = nanoui.module("nanoui") },
            .{ .name = "gui_resources", .module = gui_resources },
            .{ .name = "libglob", .module = glob.module("libglob") },
            .{ .name = "prettytable", .module = prettytable.module("prettytable") },
        },
    });

    gui_mod.addImport("zaudio", zaudio.module("root"));
    gui_mod.addOptions("build_options", options);
    gui_mod.linkLibrary(zaudio.artifact("miniaudio"));

    const gui_exe = b.addExecutable(.{
        .name = "veonida-gui",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/gui_main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "gui", .module = gui_mod },
                .{ .name = "gui_resources", .module = gui_resources },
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
    run_cli_cmd.addPassthruArgs();

    const run_gui = b.step("run", "Run the GUI app");
    const run_gui_cmd = b.addRunArtifact(gui_exe);
    run_gui.dependOn(&run_gui_cmd.step);
    run_gui_cmd.addPassthruArgs();
}
