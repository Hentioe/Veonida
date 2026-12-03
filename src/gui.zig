const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const kit = nanoui.kit;
const Manifest = @import("Manifest.zig");
const validator = @import("validator.zig");
const embeded = @import("embeded.zig");
const theme = @import("gui/theme.zig");
const icons = @import("gui/icons.zig");
const status_alert = @import("gui/status_alert.zig");
const Reporter = @import("gui/Reporter.zig");
const LabeledSection = @import("gui/LabeledSection.zig");
const WorkStatus = @import("gui/WorkStatus.zig");
const shared = @import("gui/shared.zig");

pub fn run(app_init: std.process.Init) !void {
    std.log.info("Starting GUI application...", .{});
    const app = try nanoui.App.create(app_init, .{ .name = "Veonida" });
    defer app.destroy();

    var veonida: Veonida = .init(app, app_init.io, app_init.gpa);
    veonida.reporter = Reporter.init(app, &veonida.report);
    veonida.window = try app.newWindow(.{
        .title = "Veonida - GTA 6 文件验证",
        .content = .{ .view = .init(&veonida, Veonida.view) },
        .width = shared.WINDOW_WIDTH,
        .height = shared.WINDOW_HEIGHT,
        .theme = theme.get(),
        .on_close = .{ .ctx = &veonida, .func = Veonida.onClose },
        .resizable = false,
    });

    try app.run();
}

const Veonida = struct {
    /// GUI 主线程持有普通快照；验证线程不会读取或写入这些字段，只把快照提交到主线程队列。
    const ProgressState = struct {
        info: validator.ProgressInfo = .{
            .consistent_files = 0,
            .modified_files = 0,
            .missing_files = 0,
            .total_files = 0,
        },

        fn reset(self: *ProgressState) void {
            self.info = .{
                .consistent_files = 0,
                .modified_files = 0,
                .missing_files = 0,
                .total_files = 0,
            };
        }

        fn store(self: *ProgressState, info: validator.ProgressInfo) void {
            self.info = info;
        }

        fn gridFilled(self: *const ProgressState) u8 {
            return progressPercent(self.info);
        }
    };

    const ProgressContext = struct {
        h: *Veonida,
        c: *ui.Context,
        info: validator.ProgressInfo,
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
    progress: ProgressState = .{},
    /// GUI 持有取消对象，并把停止请求从主线程传给验证工作线程。
    cancellation: validator.Cancellation = .{},
    root_path: ui.TextBuffer = .{},
    // root_path 是否可访问
    root_path_accessible: bool,
    // 记录验证是否曾经开始以及实际持续时间。时间戳使用单调时钟，避免系统时钟调整影响用时。
    validation_started_at: ?Io.Timestamp = null,
    elapsed_milliseconds: ?i64 = null,
    report: validator.ReportType = .{ .results = .empty },
    reporter: Reporter = undefined,
    workers_slider_value: f32 = 6.0, // 初始值为 6 个线程
    workers_count: usize = 6, // 实际线程数，取自 workers_slider_value 的整数部分

    fn init(app: *nanoui.App, io: Io, gpa: Allocator) Veonida {
        var root_path: ui.TextBuffer = .{};
        // 使用现有夹具路径作为首次显示值，用户未选择新目录时保持原行为。
        root_path.set(DEFAULT_ROOT_PATH);
        // 检查默认路径是否可访问
        var root_path_accessible: bool = undefined;
        if (Io.Dir.cwd().openFile(io, root_path.text(), .{ .mode = .read_only })) |file| {
            file.close(io);
            root_path_accessible = true;
        } else |err| {
            std.log.err("Failed to open default path: {s}, error: {t}", .{ root_path.text(), err });
            root_path_accessible = false;
        }

        return Veonida{
            .app = app,
            .io = io,
            .gpa = gpa,
            .root_path = root_path,
            .root_path_accessible = root_path_accessible,
        };
    }

    fn onClose(ctx: *anyopaque, _: *nanoui.Window) void {
        const h: *Veonida = @ptrCast(@alignCast(ctx));
        h.cancellation.cancel(); // 关闭时停止验证线程

        h.report.deinit(h.gpa);
        h.report = .{ .results = .empty };
    }

    fn view(h: *Veonida, c: *ui.Context) void {
        const root = ui.div(c).column().sizeFull();
        defer root.end();
        { // 导航栏
            const row = ui.div(c).row().itemsCenter().justifyBetween().p(shared.PADDING).border(shared.COLOR_CARD_BORDER).wFull();
            defer row.end();
            // 链接列表（左侧）
            h.navList(c);
            // 帮助（右侧）
            h.navIconLink(c, "questionmark.circle", "#");
        }
        h.body(c);
    }

    fn navList(h: *Veonida, c: *ui.Context) void {
        const col = ui.div(c).row().gap(20).itemsCenter();
        defer col.end();
        h.navLink(c, "doc.richtext", "介绍", "#");
        h.navLink(c, "square.and.arrow.up", "提交版本", "#");
        h.navLink(c, "arrow.triangle.branch", "开源", "https://github.com/Hentioe/Veonida");
    }

    fn navLink(_: *Veonida, c: *ui.Context, icon: []const u8, label: []const u8, url: []const u8) void {
        const row = ui.div(c).row().itemsCenter().gap(4);
        defer row.end();
        if (row.clicked()) _ = nanoui.shell.openUrl(url);
        ui.icon(c, icon, .{ .size = 14 });
        ui.text(c, label, .{ .weight = .medium });
        _ = icons.external_link.view(c, .{ .color = shared.COLOR_ICON_LINK, .size = 10 });
    }

    fn navIconLink(_: *Veonida, c: *ui.Context, icon: []const u8, url: []const u8) void {
        const row = ui.div(c);
        defer row.end();
        if (row.clicked()) _ = nanoui.shell.openUrl(url);
        ui.icon(c, icon, .{ .size = 14 });
    }

    fn body(h: *Veonida, c: *ui.Context) void {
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
                        const tr = ui.textField(c, &h.root_path, .{
                            .placeholder = "输入或选择路径",
                            .placeholder_color = shared.COLOR_TEXT_LABEL,
                            .width = .fill,
                        });
                        if (tr.changed) h.resetStates(); // 用户手动输入新路径时清除旧状态
                    }
                    if (ui.button(c, "选择文件夹", .{}).clicked) {
                        // 原生目录选择必须在主线程执行，现有平台分支负责把操作安全排入事件循环。
                        if (comptime builtin.os.tag == .macos) {
                            nanoui.App.soon(h, chooseRoot);
                        } else {
                            _ = nanoui.App.onMain(h, chooseRoot);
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
                    &h.preset_choice,
                    .{ .placeholder = "未选择", .width = shared.WINDOW_WIDTH - shared.PADDING * 2 - shared.PADDING_SECONDARY * 2 },
                );
                if (changed) h.resetStates(); // 用户选择新预设时清除旧状态

            }
            { // 线程数
                const thread_section = LabeledSection.begin(c, "工作线程");
                defer thread_section.end();
                {
                    const row_t = ui.div(c).row().gap(6).itemsCenter().justifyBetween().wFull();
                    defer row_t.end();
                    // 滑块
                    if (ui.slider(c, &h.workers_slider_value, .{ .max = 32, .min = 1, .width = .fill })) {
                        h.workers_slider_value = @round(h.workers_slider_value); // 步进 1.0
                        h.workers_count = @intFromFloat(h.workers_slider_value);
                    }
                    // 数字
                    ui.textf(c, .{}, "{d}", .{h.workers_count});
                }

                _ = status_alert.draw(c, .neutral, "线程数不是越多越好，请考虑硬盘瓶颈。", .{});
            }
            { // 状态
                const sec_s = LabeledSection.begin(c, "状态");
                defer sec_s.end();

                // 工作状态组件独立绘制图标、四项计数和耗时，避免状态快照逻辑继续堆积在主视图。
                const title: []const u8 = switch (h.state) {
                    .none => "未进行",
                    .validating => "进行中",
                    .err => "错误",
                    .report => |status| switch (status) {
                        .invalid => "未通过",
                        else => "通过",
                    },
                };
                const status: kit.Status = switch (h.state) {
                    .report => |status| switch (status) {
                        .valid => .success,
                        .non_fatal => .warning,
                        .invalid => .danger,
                    },
                    .err => .danger,
                    else => .info,
                };
                const desc = h.state.text();
                // 状态 alert 放在统计数值上方，让用户先看到验证状态，再查看具体计数。
                const status_clicked = status_alert.draw(c, status, desc, .{
                    .title = title,
                    .clickable = h.state == .report,
                    .tooltip = if (h.state == .report) "查看验证报告" else "",
                });
                if (status_clicked) {
                    h.reporter.open() catch |err| std.log.err("Failed to open reporter: {s}", .{@errorName(err)});
                }

                // 验证进行时每次重绘都基于单调开始时间派生当前耗时；结束后则继续使用 finishValidation 保存的最终值。
                WorkStatus.draw(c, h.progress.info, h.elapsedForDisplay());
            }
        }
        { // 中间容器
            const col_m = ui.div(c).column().sizeFull();
            defer col_m.end();
            // 验证期间持续重建界面，使工作线程更新的原子计数可以按显示节拍进入网格。
            // requestFrameFromAnyThread 负责唤醒主线程，animationFrame 负责让当前视图持续保留重绘节拍。
            if (h.state == .validating) c.animationFrame();
            // 进度网格从同一份原子快照读取全部计数，再由外部按当前帧换算格子数量。
            progressGrid(c, h.progress.gridFilled());
        }

        { // 底部容器
            const col_b = ui.div(c).column().gap(8).wFull();
            defer col_b.end();
            {
                const col_pb = ui.div(c).column().itemsCenter().gap(2).wFull();
                defer col_pb.end();
                // 进度条
                kit.progress(c, if (h.state == .validating) null else 0, .{});
                { // 按钮行
                    const row_b = ui.div(c).row().gap(8).justifyBetween().wFull();
                    defer row_b.end();
                    var inter_l: ui.Interaction = undefined; // 左侧按钮交互
                    var inter_r: ui.Interaction = undefined; // 右侧按钮交互
                    if (h.state == .report) {
                        inter_l = ui.button(c, "查看报告", .{
                            .width = .fill,
                            .size = 18,
                            .variant = .secondary,
                        });
                        if (inter_l.clicked) {
                            h.reporter.open() catch |err| std.log.err("Failed to open reporter: {s}", .{@errorName(err)});
                        }
                    }
                    if (h.state == .validating) {
                        inter_r = ui.button(c, "停止", .{
                            .width = .fill,
                            .size = 18,
                            .variant = .danger,
                        });
                    } else {
                        const t = if (h.state == .report) "重新验证" else "验证";
                        inter_r = ui.button(c, t, .{
                            .width = .fill,
                            .size = 18,
                            .variant = .primary,
                            .disabled = !h.root_path_accessible,
                        });
                    }
                    if (inter_r.clicked) {
                        if (h.state == .validating) {
                            // 停止按钮只发布协作取消标志，不强制杀死工作线程或破坏报告内存。
                            h.cancellation.cancel();
                            return;
                        }
                        if (h.preset_choice == null) {
                            h.state = .{ .err = "请选择预设版本" };
                            return;
                        }
                        h.state = .validating;
                        h.cancellation.reset();
                        h.progress.reset();
                        // 在实际线程启动前记录开始时间；若线程创建失败，立即清除时间，避免展示虚假的用时。
                        h.validation_started_at = Io.Timestamp.now(h.io, .awake);
                        h.elapsed_milliseconds = null;
                        const t = std.Thread.spawn(.{}, validateWork, .{ h, c }) catch |err| {
                            std.log.err("Failed to spawn validation thread: {t}", .{err});
                            h.validation_started_at = null;
                            h.state = .{ .err = "线程启动失败" };
                            return;
                        };

                        t.detach();
                    }
                }
            }
        }
    }

    fn resetStates(h: *Veonida) void {
        std.log.info("Resetting states...", .{});
        h.state = .none;
        h.progress.reset();
        h.validation_started_at = null;
        h.elapsed_milliseconds = null;
        h.report.deinit(h.gpa);
        h.report = .{ .results = .empty };
        // 立即检查路径可访问性
        h.checkPathAccessible();
        if (!h.root_path_accessible) {
            h.state = .{ .err = "路径不存在或不可访问" };
        }
    }

    fn checkPathAccessible(h: *Veonida) void {
        const path = h.root_path.text();
        if (path.len == 0) {
            h.root_path_accessible = false;
        } else {
            const file = Io.Dir.cwd().openFile(h.io, path, .{ .mode = .read_only }) catch |err| {
                std.log.err("Failed to open path: {s}, error: {t}", .{ path, err });
                h.root_path_accessible = false;
                return;
            };
            defer file.close(h.io);
            h.root_path_accessible = true;
        }
    }

    // 在主线程打开原生目录选择器，并把第一个且唯一的选择结果写入路径文本框。
    fn chooseRoot(ctx: ?*anyopaque) callconv(.c) void {
        const h: *Veonida = @ptrCast(@alignCast(ctx.?));
        const options = nanoui.dialog.OpenOptions{
            .title = "选择游戏文件夹",
            .button = "选择",
            .directory = h.root_path.text(),
            .files = false,
            .directories = true,
            .multiple = false,
        };
        const paths = openRootDialog(h, options) catch |err| {
            std.log.err("打开文件夹选择器失败: {t}", .{err});
            return;
        };

        const selected = paths orelse return;
        defer nanoui.dialog.freePaths(h.gpa, selected);
        if (selected.len == 0) return;

        // TextBuffer 会复制文本并负责后续生命周期，因此无需保留 dialog 分配的切片。
        h.root_path.set(selected[0]);
        h.resetStates(); // 选择新路径后清除旧状态
        h.checkPathAccessible(); // 立即检查路径可访问性
    }

    // Linux 使用窗口所有者让原生对话框保持模态；其他桌面平台沿用通用 open 接口。
    fn openRootDialog(h: *Veonida, options: nanoui.dialog.OpenOptions) !?[][]u8 {
        if (comptime builtin.os.tag == .linux) {
            return nanoui.dialog.openForWindow(h.gpa, h.window, options);
        }
        return nanoui.dialog.open(h.gpa, options);
    }

    // 进度网格组件
    fn progressGrid(c: *ui.Context, progress_percent: u8) void {
        // 卡片提供固定内边距、浅色纯色背景和圆角，使进度网格拥有独立视觉边界。
        const card = ui.div(c)
            .column()
            .p(shared.PADDING_SECONDARY)
            .bg(shared.COLOR_BG_SECONDARY)
            .rounded(shared.RADIUS_PRIMARY)
            .border(shared.COLOR_CARD_BORDER)
            .justifyCenter()
            .sizeFull();
        defer card.end();

        const grid = ui.div(c).column().gap(shared.GRID_GAP).wFull();
        defer grid.end();

        const filled = @min(progress_percent, shared.GRID_CELL_COUNT);
        for (0..shared.GRID_ROWS) |row| {
            // 保持整行全宽，并用 space-between 将剩余宽度均匀分配到格子之间，使左右格子贴近卡片内边缘。
            const row_div = ui.div(c).row().wFull().justifyBetween();
            defer row_div.end();

            for (0..shared.GRID_COLUMNS) |column| {
                const cell_index = row * shared.GRID_COLUMNS + column;
                // 顺序点亮网格；偏白浅灰表示未完成，柔和浅绿表示已经完成。
                const cell_color = if (cell_index < filled)
                    shared.COLOR_GRID_GREEN
                else
                    shared.COLOR_GRID_INCOMPLETE;
                // 小方块本身同样使用圆角，使它看起来像精致的分段进度指示器。
                ui.div(c).size(shared.GRID_CELL_SIZE, shared.GRID_CELL_SIZE).rounded(shared.GRID_CELL_RADIUS).bg(cell_color).end();
            }
        }
    }

    fn validateWork(h: *Veonida, c: *ui.Context) void {
        defer c.requestFrameFromAnyThread();
        defer h.finishValidation();
        std.log.info("Starting validation...", .{});
        var preset_name: []const u8 = undefined;
        if (h.preset_choice) |i| {
            preset_name = SELECT_PRESETS[i];
        } else {
            std.log.err("Preset choice is null, cannot proceed with validation", .{});
            h.state = .{ .err = "预设选择为空" };
            return;
        }

        var manifest_json: []const u8 = undefined;
        if (embeded.find(preset_name)) |json| {
            manifest_json = json;
        } else {
            std.log.err("Preset not found: {s}", .{preset_name});
            h.state = .{ .err = "未找到预设清单" };
            return;
        }

        const parsed = std.json.parseFromSlice(
            Manifest,
            h.gpa,
            manifest_json,
            .{ .ignore_unknown_fields = true }, // Prevents errors on unmapped JSON keys
        ) catch |err| {
            std.log.err("Failed to parse manifest JSON: {t}", .{err});
            h.state = .{ .err = "解析验证清单失败" };
            return;
        };
        defer parsed.deinit();

        var progress_context = Veonida.ProgressContext{ .h = h, .c = c, .info = .{
            .consistent_files = 0,
            .modified_files = 0,
            .missing_files = 0,
            .total_files = 0,
        } }; // 回调只提交快照，普通状态更新留给主线程。
        var report = validator.validate(
            h.gpa,
            h.io,
            parsed.value,
            h.root_path.text(),
            .{
                .workers = h.workers_count,
                .progress = .{
                    .callback = Veonida.reportProgress,
                    .context = @ptrCast(&progress_context),
                },
                .cancellation = &h.cancellation,
            },
        ) catch |err| {
            std.log.err("Validation failed: {t}", .{err});
            // 用户主动停止时使用明确状态，而不是把协作取消误报成内部验证错误。
            h.state = if (h.cancellation.isCancelled())
                .{ .err = "验证已取消" }
            else
                .{ .err = "验证过程中出现错误" };
            return;
        };

        const status = report.status();
        report.sortResults();

        h.report.deinit(h.gpa);
        h.report = report;

        h.state = .{ .report = status };
        std.log.info("Validation completed with status: {t}", .{status});
    }

    // 主线程在动画帧中读取实时耗时；验证未开始和结束后分别回退到零或最终耗时。
    fn elapsedForDisplay(h: *Veonida) i64 {
        if (h.state == .validating) {
            if (h.validation_started_at) |started| {
                return started.durationTo(Io.Timestamp.now(h.io, .awake)).toMilliseconds();
            }
        }
        return @max(h.elapsed_milliseconds orelse 0, 0);
    }

    // 每次工作线程退出时计算耗时，所有成功或失败分支都通过同一个 defer 收口。
    fn finishValidation(h: *Veonida) void {
        const started = h.validation_started_at orelse return;
        const ended = Io.Timestamp.now(h.io, .awake);
        // 保存毫秒级耗时，使不足一秒的验证可以准确展示；秒和分钟格式由后续文本函数换算。
        h.elapsed_milliseconds = started.durationTo(ended).toMilliseconds();
        h.validation_started_at = null;
    }

    fn reportProgress(ctx: *anyopaque, info: validator.ProgressInfo) void {
        const progress: *ProgressContext = @ptrCast(@alignCast(ctx));
        const update = progress.h.gpa.create(ProgressContext) catch return;
        update.* = .{
            .h = progress.h,
            .c = progress.c,
            .info = info,
        };
        // 跨线程回调只提交快照；普通状态更新必须留在 nanoui 主线程执行。
        _ = nanoui.App.onMain(update, applyProgressUpdate);
    }

    fn applyProgressUpdate(ctx: ?*anyopaque) callconv(.c) void {
        const update: *ProgressContext = @ptrCast(@alignCast(ctx.?));
        defer update.h.gpa.destroy(update);
        update.h.progress.store(update.info);
        update.c.requestFrameFromAnyThread();
    }
};

/// 根据完整进度快照换算网格格子数；百分比只保留为 UI 展示的派生值，不存储为重复状态。
fn progressPercent(info: validator.ProgressInfo) u8 {
    const completed = info.consistent_files + info.modified_files + info.missing_files;
    if (info.total_files == 0) return 0;
    const filled = (completed * shared.GRID_CELL_COUNT) / info.total_files;
    return @as(u8, @intCast(@min(filled, shared.GRID_CELL_COUNT)));
}

// todo: 此变量根据编译模式更改
pub const DEFAULT_ROOT_PATH = "tests/fixtures/game";
pub const SELECT_PRESETS: []const []const u8 = &.{
    embeded.NAME_GTA6_XBOX_V1_0_2_1_CYBERLEEK,
    embeded.NAME_GTA6_XBOX_V1_0_2_1_FITGIRL,
};
