const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const kit = nanoui.kit;
const Manifest = @import("../Manifest.zig");
const validator = @import("../validator.zig");
const embeded = @import("../embeded.zig");
const icons = @import("icons.zig");
const status_alert = @import("status_alert.zig");
const Reporter = @import("Reporter.zig");
const LabeledSection = @import("LabeledSection.zig");
const WorkStatus = @import("WorkStatus.zig");
const shared = @import("shared.zig");
const theme = @import("theme.zig");
const audio = @import("audio.zig");
const resources = @import("gui_resources");
const Progress = @import("main/Progress.zig");
const progress_grid = @import("main/progress_grid.zig");
const update_checker = @import("../update_checker.zig");
const build_options = @import("build_options");
const Self = @This();

const UpdateCallback = struct {
    s: *Self,
    status: update_checker.AsyncStatus,
};

/// 保存后台检查结果，主线程只读取是否有更新以及对应发布页地址。
const UpdateStatus = struct {
    has_update: bool = false,
    url: []const u8 = "",
};

const State = union(enum) {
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
};

app: *nanoui.App,
window: *nanoui.Window = undefined,
io: Io,
gpa: Allocator,
state: State = .none,
preset_choice: ?usize = 0,
progress: Progress = .{},
/// GUI 持有取消对象，并把停止请求从主线程传给验证工作线程。
cancellation: validator.Cancellation = .{},
root_path: ui.TextBuffer = .{},
// root_path 是否可访问
root_path_accessible: bool,
// 记录验证是否曾经开始以及实际持续时间。时间戳使用单调时钟，避免系统时钟调整影响用时。
validation_started_at: ?Io.Timestamp = null,
elapsed_milliseconds: ?i64 = null,
report: validator.ReportType = .{ .results = .empty },
/// 后台更新检查的结构化结果，由主线程用于展示更新链接。
update_status: UpdateStatus = .{},
reporter: Reporter = undefined,
workers_slider_value: f32 = 6.0, // 初始值为 6 个线程
workers_count: usize = 6, // 实际线程数，取自 workers_slider_value 的整数部分

pub fn open(s: *Self, app: *nanoui.App) !void {
    // todo: 将 reporter 初始化移动到 Main.init 中
    s.reporter = Reporter.init(app, &s.report);
    s.window = try app.newWindow(.{
        .title = "Veonida - GTA 6 文件验证",
        .content = .{ .view = .init(s, view) },
        .width = shared.WINDOW_WIDTH,
        .height = shared.WINDOW_HEIGHT,
        .theme = theme.get(),
        .icon = resources.app_icon,
        .on_close = .{ .ctx = s, .func = onClose },
        .resizable = false,
    });

    // 检查放在窗口打开之后：网络等待不得占用 nanoui 主线程或阻断窗口首次绘制。
    update_checker.checkForUpdateAsync(
        s.gpa,
        s.io,
        build_options.version,
        s,
        onUpdateChecked,
    ) catch |err| std.log.warn("Failed to start update check: {t}", .{err});
}

pub fn init(app: *nanoui.App, io: Io, gpa: Allocator) !Self {
    const default_path = try allocDefaultRootPath(gpa);
    defer gpa.free(default_path);
    var root_path: ui.TextBuffer = .{};
    root_path.set(default_path);
    // 检查默认路径是否可访问
    var root_path_accessible: bool = false;
    if (root_path.buf.items.len != 0) (if (Io.Dir.cwd().openFile(io, root_path.text(), .{ .mode = .read_only })) |file| {
        file.close(io);
        root_path_accessible = true;
    } else |err| {
        std.log.warn("Failed to open default path: {s}, error: {t}", .{ root_path.text(), err });
    });

    return Self{
        .app = app,
        .io = io,
        .gpa = gpa,
        .root_path = root_path,
        .root_path_accessible = root_path_accessible,
    };
}

fn onUpdateChecked(ctx: *anyopaque, status: *const update_checker.AsyncStatus) callconv(.c) void {
    const s: *Self = @ptrCast(@alignCast(ctx));
    const callback = s.gpa.create(UpdateCallback) catch {
        discardAsyncStatus(s.gpa, status.*);
        return;
    };
    callback.* = .{ .s = s, .status = status.* };

    // 工作线程不能直接修改界面状态；失败时立即释放结果，避免更新提示对象泄漏。
    if (!nanoui.App.onMain(callback, applyUpdateResult)) {
        discardAsyncStatus(s.gpa, status.*);
        s.gpa.destroy(callback);
    }
}

fn applyUpdateResult(ctx: ?*anyopaque) callconv(.c) void {
    const callback: *UpdateCallback = @ptrCast(@alignCast(ctx.?));
    defer callback.s.gpa.destroy(callback);

    switch (callback.status) {
        .ok => |*result| {
            if (!result.has_update) {
                result.deinit(callback.s.gpa);
                return;
            }

            callback.s.update_status = .{
                .has_update = true,
                .url = "https://github.com/Hentioe/Veonida/releases/latest",
            };
            result.deinit(callback.s.gpa);
            callback.s.window.redraw();
        },
        .err => |err| std.log.warn("Failed to check for update: {t}", .{err}),
    }
}

fn discardAsyncStatus(gpa: std.mem.Allocator, status: update_checker.AsyncStatus) void {
    switch (status) {
        .ok => |result| {
            var mutable = result;
            mutable.deinit(gpa);
        },
        .err => {},
    }
}

fn onClose(ctx: *anyopaque, _: *nanoui.Window) void {
    const s: *Self = @ptrCast(@alignCast(ctx));
    s.cancellation.cancel(); // 关闭时停止验证线程

    s.update_status = .{};
    s.report.deinit(s.gpa);
    s.report = .{ .results = .empty };
}

fn view(s: *Self, c: *ui.Context) void {
    const root = ui.div(c).column().sizeFull();
    defer root.end();
    { // 导航栏
        const row = ui.div(c).row().itemsCenter().justifyBetween().p(shared.PADDING).border(shared.COLOR_CARD_BORDER).wFull();
        defer row.end();
        // 链接列表（左侧）
        s.navList(c);
        // 帮助（右侧）
        s.navIconLink(c, "questionmark.circle", "https://blog.hentioe.dev/posts/verify-gta-6-game-security-using-veonida.html#%E5%B8%AE%E5%8A%A9");
    }
    s.body(c);
}

fn navList(s: *Self, c: *ui.Context) void {
    const col = ui.div(c).row().gap(20).itemsCenter();
    defer col.end();
    s.navLink(c, "doc.richtext", "介绍", "https://blog.hentioe.dev/posts/verify-gta-6-game-security-using-veonida.html");
    s.navLink(c, "square.and.arrow.up", "提交版本", "https://github.com/Hentioe/Veonida/issues/1");
    s.navLink(c, "arrow.triangle.branch", "开源", "https://github.com/Hentioe/Veonida");
    if (s.update_status.has_update) if (kit.button(c, "发现新版本", .{ .variant = .link, .size = .sm }).clicked) {
        _ = nanoui.shell.openUrl(s.update_status.url);
    };
}

fn navLink(_: *Self, c: *ui.Context, icon: []const u8, label: []const u8, url: []const u8) void {
    const row = ui.div(c).row().itemsCenter().gap(4);
    defer row.end();
    if (row.clicked()) _ = nanoui.shell.openUrl(url);
    ui.icon(c, icon, .{ .size = 14 });
    ui.text(c, label, .{ .weight = .medium });
    _ = icons.external_link.view(c, .{ .color = shared.COLOR_ICON_LINK, .size = 10 });
}

fn navIconLink(_: *Self, c: *ui.Context, icon: []const u8, url: []const u8) void {
    const row = ui.div(c);
    defer row.end();
    if (row.clicked()) _ = nanoui.shell.openUrl(url);
    ui.icon(c, icon, .{ .size = 14 });
}

fn body(s: *Self, c: *ui.Context) void {
    const col = ui.div(c)
        .column()
        .p(shared.PADDING)
        .gap(shared.GAP_PRIMARY)
        .bg(shared.COLOR_BG_PRIMIARY)
        .justifyBetween()
        .sizeFull();
    defer col.end();

    { // 顶部容器
        const col_t = ui.div(c).column().center().gap(shared.GAP_PRIMARY);
        defer col_t.end();
        { // 路径
            const sec_p = LabeledSection.begin(c, "游戏路径");
            defer sec_p.end();
            {
                const row_p = ui.div(c).row().gap(4).itemsCenter().wFull();
                defer row_p.end();

                { // grow 控制文本框占据剩余宽度，同时 scroll_x 和 clip 防止文本内容撑宽整行。
                    _ = c.open(.{ .direction = .row, .grow = 1, .scroll_x = true, .clip = true }, null);
                    defer c.end();
                    const tr = ui.textField(c, &s.root_path, .{
                        .placeholder = "输入或选择路径",
                        .placeholder_color = shared.COLOR_TEXT_LABEL,
                        .width = .fill,
                    });
                    if (tr.changed) s.resetStates(); // 用户手动输入新路径时清除旧状态
                }
                if (ui.button(c, "选择文件夹", .{}).clicked) {
                    // 原生目录选择必须在主线程执行，现有平台分支负责把操作安全排入事件循环。
                    if (comptime builtin.os.tag == .macos) {
                        nanoui.App.soon(s, chooseRoot);
                    } else {
                        _ = nanoui.App.onMain(s, chooseRoot);
                    }
                }
            }
        }
        { // 预设基准
            const preset_section = LabeledSection.begin(c, "验证基准");
            defer preset_section.end();

            // kit.select 接收应用持有的索引指针，并在本帧选择变化时更新状态。
            const changed = kit.select(
                c,
                "preset",
                SELECT_PRESETS,
                &s.preset_choice,
                .{ .placeholder = "未选择", .width = shared.WINDOW_WIDTH - shared.PADDING * 2 - shared.PADDING_SECONDARY * 2 },
            );
            if (changed) s.resetStates(); // 用户选择新预设时清除旧状态

        }
        { // 线程数
            const thread_section = LabeledSection.begin(c, "工作线程");
            defer thread_section.end();
            {
                const row_t = ui.div(c).row().gap(6).itemsCenter().justifyBetween().wFull();
                defer row_t.end();
                // 滑块
                if (ui.slider(c, &s.workers_slider_value, .{ .max = 32, .min = 1, .width = .fill })) {
                    s.workers_slider_value = @round(s.workers_slider_value); // 步进 1.0
                    s.workers_count = @intFromFloat(s.workers_slider_value);
                }
                // 数字
                ui.textf(c, .{}, "{d}", .{s.workers_count});
            }

            _ = status_alert.draw(c, .neutral, "线程数不是越多越好，请考虑硬盘瓶颈。", .{});
        }
        { // 状态
            const sec_s = LabeledSection.begin(c, "状态");
            defer sec_s.end();

            // 工作状态组件独立绘制图标、四项计数和耗时，避免状态快照逻辑继续堆积在主视图。
            const title: []const u8 = switch (s.state) {
                .none => "未进行",
                .validating => "进行中",
                .err => "错误",
                .report => |status| switch (status) {
                    .invalid => "未通过",
                    else => "通过",
                },
            };
            const status: kit.Status = switch (s.state) {
                .report => |status| switch (status) {
                    .valid => .success,
                    .non_fatal => .warning,
                    .invalid => .danger,
                },
                .err => .danger,
                else => .info,
            };
            const desc = s.state.text();
            // 状态 alert 放在统计数值上方，让用户先看到验证状态，再查看具体计数。
            const status_clicked = status_alert.draw(c, status, desc, .{
                .title = title,
                .clickable = s.state == .report,
                .tooltip = if (s.state == .report) "查看验证报告" else "",
            });
            if (status_clicked) {
                s.reporter.open() catch |err| std.log.err("Failed to open reporter: {s}", .{@errorName(err)});
            }

            // 验证进行时每次重绘都基于单调开始时间派生当前耗时；结束后则继续使用 finishValidation 保存的最终值。
            WorkStatus.draw(c, s.progress.info, s.elapsedForDisplay());
        }
    }
    { // 中间容器
        const col_m = ui.div(c).column().sizeFull();
        defer col_m.end();
        // 验证期间持续重建界面，使工作线程更新的原子计数可以按显示节拍进入网格。
        // requestFrameFromAnyThread 负责唤醒主线程，animationFrame 负责让当前视图持续保留重绘节拍。
        if (s.state == .validating) c.animationFrame();
        // 进度网格从同一份原子快照读取全部计数，再由外部按当前帧换算格子数量。
        progress_grid.view(c, s.progress.gridFilled());
    }

    { // 底部容器
        const col_b = ui.div(c).column().gap(8).wFull();
        defer col_b.end();
        {
            const col_pb = ui.div(c).column().itemsCenter().gap(2).wFull();
            defer col_pb.end();
            // 进度条
            kit.progress(c, if (s.state == .validating) null else s.progress.normalized(), .{});
            { // 按钮行
                const row_b = ui.div(c).row().gap(8).justifyBetween().wFull();
                defer row_b.end();
                var inter_l: ui.Interaction = undefined; // 左侧按钮交互
                var inter_r: ui.Interaction = undefined; // 右侧按钮交互
                if (s.state == .report) {
                    inter_l = ui.button(c, "查看报告", .{
                        .width = .fill,
                        .size = 18,
                        .variant = .secondary,
                    });
                    if (inter_l.clicked) {
                        s.reporter.open() catch |err| std.log.err("Failed to open reporter: {s}", .{@errorName(err)});
                    }
                }
                if (s.state == .validating) {
                    inter_r = ui.button(c, "停止", .{
                        .width = .fill,
                        .size = 18,
                        .variant = .danger,
                    });
                } else {
                    const t = if (s.state == .report) "重新验证" else "验证";
                    inter_r = ui.button(c, t, .{
                        .width = .fill,
                        .size = 18,
                        .variant = .primary,
                        .disabled = !s.root_path_accessible,
                    });
                }
                if (inter_r.clicked) {
                    if (s.state == .validating) {
                        // 停止按钮只发布协作取消标志，不强制杀死工作线程或破坏报告内存。
                        s.cancellation.cancel();
                        return;
                    }
                    if (s.preset_choice == null) {
                        s.state = .{ .err = "请选择预设版本" };
                        return;
                    }
                    s.state = .validating;
                    s.cancellation.reset();
                    s.progress.reset();
                    // 在实际线程启动前记录开始时间；若线程创建失败，立即清除时间，避免展示虚假的用时。
                    s.validation_started_at = Io.Timestamp.now(s.io, .awake);
                    s.elapsed_milliseconds = null;
                    const t = std.Thread.spawn(.{}, validateWork, .{ s, c }) catch |err| {
                        std.log.err("Failed to spawn validation thread: {t}", .{err});
                        s.validation_started_at = null;
                        s.state = .{ .err = "线程启动失败" };
                        return;
                    };

                    t.detach();
                }
            }
        }
    }
}

fn resetStates(s: *Self) void {
    std.log.info("Resetting states...", .{});
    s.state = .none;
    s.progress.reset();
    s.validation_started_at = null;
    s.elapsed_milliseconds = null;
    s.report.deinit(s.gpa);
    s.report = .{ .results = .empty };
    // 立即检查路径可访问性
    s.checkPathAccessible();
    if (!s.root_path_accessible) {
        s.state = .{ .err = "路径不存在或不可访问" };
    }
}

fn checkPathAccessible(s: *Self) void {
    const path = s.root_path.text();
    if (path.len == 0) {
        s.root_path_accessible = false;
    } else {
        const file = Io.Dir.cwd().openFile(s.io, path, .{ .mode = .read_only }) catch |err| {
            std.log.err("Failed to open path: {s}, error: {t}", .{ path, err });
            s.root_path_accessible = false;
            return;
        };
        defer file.close(s.io);
        s.root_path_accessible = true;
    }
}

// 在主线程打开原生目录选择器，并把第一个且唯一的选择结果写入路径文本框。
fn chooseRoot(ctx: ?*anyopaque) callconv(.c) void {
    const s: *Self = @ptrCast(@alignCast(ctx.?));
    const options = nanoui.dialog.OpenOptions{
        .title = "选择游戏文件夹",
        .button = "选择",
        .directory = s.root_path.text(),
        .files = false,
        .directories = true,
        .multiple = false,
    };
    const paths = openRootDialog(s, options) catch |err| {
        std.log.err("打开文件夹选择器失败: {t}", .{err});
        return;
    };

    const selected = paths orelse return;
    defer nanoui.dialog.freePaths(s.gpa, selected);
    if (selected.len == 0) return;

    // TextBuffer 会复制文本并负责后续生命周期，因此无需保留 dialog 分配的切片。
    s.root_path.set(selected[0]);
    s.resetStates(); // 选择新路径后清除旧状态
    s.checkPathAccessible(); // 立即检查路径可访问性
}

// Linux 使用窗口所有者让原生对话框保持模态；其他桌面平台沿用通用 open 接口。
fn openRootDialog(s: *Self, options: nanoui.dialog.OpenOptions) !?[][]u8 {
    if (comptime builtin.os.tag == .linux) {
        return nanoui.dialog.openForWindow(s.gpa, s.window, options);
    }
    return nanoui.dialog.open(s.gpa, options);
}

fn validateWork(s: *Self, c: *ui.Context) void {
    defer c.requestFrameFromAnyThread();
    defer s.finishValidation();
    defer {
        // 根据状态播放特定音频
        var is_invalid = false;
        switch (s.state) {
            .err => is_invalid = true,
            .report => |r| is_invalid = r == .invalid,
            else => {},
        }
        const is: audio.InternalSound = if (is_invalid) .invalid else .alert;
        audio.play(is) catch |err| std.log.err("Failed to play sound: {t}", .{err});
    }
    std.log.info("Starting validation...", .{});
    var preset_name: []const u8 = undefined;
    if (s.preset_choice) |i| {
        preset_name = SELECT_PRESETS[i];
    } else {
        std.log.err("Preset choice is null, cannot proceed with validation", .{});
        s.state = .{ .err = "预设选择为空" };
        return;
    }

    var manifest_json: []const u8 = undefined;
    if (embeded.find(preset_name)) |json| {
        manifest_json = json;
    } else {
        std.log.err("Preset not found: {s}", .{preset_name});
        s.state = .{ .err = "未找到预设清单" };
        return;
    }

    const parsed = std.json.parseFromSlice(
        Manifest,
        s.gpa,
        manifest_json,
        .{ .ignore_unknown_fields = true }, // Prevents errors on unmapped JSON keys
    ) catch |err| {
        std.log.err("Failed to parse manifest JSON: {t}", .{err});
        s.state = .{ .err = "解析验证清单失败" };
        return;
    };
    defer parsed.deinit();

    var progress_context = Progress.Context{ .ui_content = s, .ui_context = c, .info = .{
        .consistent_files = 0,
        .modified_files = 0,
        .missing_files = 0,
        .other_files = 0,
        .total_files = 0,
    } }; // 回调只提交快照，普通状态更新留给主线程。
    var report = validator.validate(
        s.gpa,
        s.io,
        parsed.value,
        s.root_path.text(),
        .{
            .workers = s.workers_count,
            .progress = .{
                .callback = reportProgress,
                .context = @ptrCast(&progress_context),
            },
            .cancellation = &s.cancellation,
        },
    ) catch |err| {
        std.log.err("Validation failed: {t}", .{err});
        // 用户主动停止时使用明确状态，而不是把协作取消误报成内部验证错误。
        s.state = if (s.cancellation.isCancelled())
            .{ .err = "验证已取消" }
        else
            .{ .err = "验证过程中出现错误" };
        return;
    };

    const status = report.status();
    report.sortResults();

    s.report.deinit(s.gpa);
    s.report = report;

    s.state = .{ .report = status };
    std.log.info("Validation completed with status: {t}", .{status});
}

// 主线程在动画帧中读取实时耗时；验证未开始和结束后分别回退到零或最终耗时。
fn elapsedForDisplay(s: *Self) i64 {
    if (s.state == .validating) {
        if (s.validation_started_at) |started| {
            return started.durationTo(Io.Timestamp.now(s.io, .awake)).toMilliseconds();
        }
    }
    return @max(s.elapsed_milliseconds orelse 0, 0);
}

// 每次工作线程退出时计算耗时，所有成功或失败分支都通过同一个 defer 收口。
fn finishValidation(s: *Self) void {
    const started = s.validation_started_at orelse return;
    const ended = Io.Timestamp.now(s.io, .awake);
    // 保存毫秒级耗时，使不足一秒的验证可以准确展示；秒和分钟格式由后续文本函数换算。
    s.elapsed_milliseconds = started.durationTo(ended).toMilliseconds();
    s.validation_started_at = null;
}

fn reportProgress(ctx: *anyopaque, info: validator.ProgressInfo) void {
    const progress: *Progress.Context = @ptrCast(@alignCast(ctx));
    const update = progress.ui_content.gpa.create(Progress.Context) catch return;
    update.* = .{
        .ui_content = progress.ui_content,
        .ui_context = progress.ui_context,
        .info = info,
    };
    // 跨线程回调只提交快照；普通状态更新必须留在 nanoui 主线程执行。
    _ = nanoui.App.onMain(update, applyProgressUpdate);
}

fn applyProgressUpdate(ctx: ?*anyopaque) callconv(.c) void {
    const update: *Progress.Context = @ptrCast(@alignCast(ctx.?));
    defer update.ui_content.gpa.destroy(update);
    update.ui_content.progress.store(update.info);
    update.ui_context.requestFrameFromAnyThread();
}

fn allocDefaultRootPath(gpa: Allocator) ![]const u8 {
    if (builtin.mode == .debug) {
        const paths = [_][]const u8{ "tests", "fixtures", "game" };
        return try std.fmt.allocPrint(gpa, "{f}", .{std.fs.path.fmtJoin(&paths)});
    } else {
        return try gpa.dupe(u8, "");
    }
}

const SELECT_PRESETS: []const []const u8 = blk: {
    const all = [_][]const u8{
        embeded.NAME_TEST_LINUX_0_0_1_DEV, // 仅 debug 存在
        embeded.NAME_GTA6_XBOX_V1_0_2_1_CYBERLEEK,
        embeded.NAME_GTA6_XBOX_V1_0_2_1_FITGIRL,
    };
    break :blk if (builtin.mode == .debug) &all else all[1..];
};
