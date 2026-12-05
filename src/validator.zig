const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const libglob = @import("libglob");
const Manifest = @import("Manifest.zig");
const relative_path = @import("relative_path.zig");
const parallel = @import("parallel.zig");
const Report = @import("validator/Report.zig");
const Observation = @import("validator/Observation.zig");

// 新 API 使用中性验证结果命名；Issue* 别名保留给尚未迁移的外部调用方。
pub const ResultKind = Report.ResultKind;
pub const ResultSeverity = Report.ResultSeverity;
pub const ValidationResult = Report.ValidationResult;
pub const IssueKind = Report.IssueKind;
pub const IssueSeverity = Report.IssueSeverity;
pub const Issue = Report.Issue;
pub const ReportStatus = Report.Status;
pub const ReportType = Report;

pub const Error = Allocator.Error || Manifest.ValidationError || parallel.Error || error{
    /// 并行工作线程数无效。
    InvalidWorkers,
    /// 目录遍历失败。
    UnableToTraverse,
    /// 扫描条目路径无效。
    InvalidScanEntry,
    /// 排除 glob 无效。
    InvalidExclude,
    /// 文件摘要格式无效。
    InvalidDigest,
};

/// 验证并行参数由调用方显式提供，不根据清名单条目数量推算线程数。
/// 进度快照只携带真实计数；外部需要进度百分比时自行用已验证数除以总文件数。
/// 进度快照统一携带一致、修改、缺失、其它和总文件数；外部可自行换算百分比。
pub const ProgressInfo = struct {
    /// 摘要和尺寸均与清单一致的文件数。
    consistent_files: usize,
    /// 尺寸、摘要或类型已经发生变化的文件数。
    modified_files: usize,
    /// 清单要求但本地不存在的文件数。
    missing_files: usize,
    /// 未归入一致、已修改或缺失分类的文件数。
    other_files: usize,
    /// 本次清单中普通文件的总数。
    total_files: usize,
};

/// 每验证完一个清单文件就发布一次计数快照，不再发送阶段百分比。
pub const ProgressCallback = *const fn (*anyopaque, ProgressInfo) void;

/// 回调和回调上下文必须成组传递，调用方无需维护两个可能失配的字段。
pub const Progress = struct {
    callback: ProgressCallback,
    context: *anyopaque,
};

/// 队列事件只在调用 parallel.run 的验证线程中转换为外部计数快照。
const ParallelProgressContext = struct {
    external: ?Progress,
    consistent_files: usize,
    modified_files: usize,
    missing_files: usize,
    other_files: usize,
    total_files: usize,

    fn callback(ctx: *anyopaque, completion: parallel.Completion) void {
        const progress: *ParallelProgressContext = @ptrCast(@alignCast(ctx));
        if (completion.hash_mismatch) {
            progress.modified_files += 1;
        } else if (completion.err) |err| {
            // 读取错误无法归入已修改或缺失，因此计入其它；取消操作不计为完成条目。
            if (err != error.OperationCancelled) progress.other_files += 1;
        } else {
            progress.consistent_files += 1;
        }
        if (progress.external) |external| {
            external.callback(external.context, .{
                .consistent_files = progress.consistent_files,
                .modified_files = progress.modified_files,
                .missing_files = progress.missing_files,
                .other_files = progress.other_files,
                .total_files = progress.total_files,
            });
        }
    }
};

/// 验证器可由调用方持有并发布取消请求，供外部停止按钮使用。
pub const Cancellation = parallel.Cancellation;

pub const ValidateOptions = struct {
    workers: usize = 4,
    /// 可选进度对象；验证器每处理完一个普通文件就传回实时计数快照。
    progress: ?Progress = null,
    /// 可选取消对象；设置后，验证线程和并行哈希会协作退出。
    cancellation: ?*Cancellation = null,
};

const findObservedFile = Observation.findObservedFile;
const findSymlink = Observation.findSymlink;
const findPath = Observation.findPath;
const decodeHash = Observation.decodeHash;

/// 校验清单并逐项比较指定游戏目录；致命差异立即结束，缺失和新增差异汇总到报告。
pub fn validate(
    allocator: Allocator,
    io: Io,
    manifest: Manifest,
    root_path: []const u8,
    options: ValidateOptions,
) Error!Report {
    // 0 工作线程无法执行并行摘要任务，参数应在清单校验前直接拒绝。
    if (options.workers == 0) return error.InvalidWorkers;
    // 调用方可能在工作线程启动前就发布停止请求；此时不读取清单或目录，直接收敛为取消错误。
    if (options.cancellation) |cancellation| {
        if (cancellation.isCancelled()) return error.OperationCancelled;
    }
    try Manifest.validate(allocator, manifest);

    // 报告先创建空数组；errdefer 会释放已分配的 report 字符串和数组，避免失败后泄漏。
    var report = Report{ .results = .empty };
    errdefer report.deinit(allocator);

    var root = Io.Dir.cwd().openDir(io, root_path, .{
        .iterate = true,
        .follow_symlinks = false,
    }) catch {
        // 根目录无法打开属于读取错误报告，不伪装成清单校验成功后的逐项缺失。
        try report.appendResult(allocator, .read_error, root_path, null, null);
        return report;
    };
    defer root.close(io);

    // 本地观察快照只保存排除规则之外的类型、路径和文件尺寸。
    var observation = Observation{
        .files = .empty,
        .dirs = .empty,
        .symlinks = .empty,
    };
    errdefer observation.deinit(allocator);
    // 先建立完整本地快照，再把清单条目逐一与其比较。
    try observeEntries(allocator, io, root, manifest.excludes, &observation, options.cancellation);

    // 链接变成普通文件是致命前置问题；先检查可避免启动哈希任务后才发现类型冲突。
    // 符号链接类型冲突会记录致命差异，但继续比对其余清单条目，报告完整呈现验证全貌。
    _ = try compareExpectedSymlinks(allocator, manifest.symlinks, &observation, &report, options.cancellation);

    // 尺寸和摘要不一致都是致命差异，但仍继续汇总目录、新增项与成功项。
    _ = try compareExpectedFiles(allocator, io, root, manifest.files, &observation, &report, options.workers, options);

    // 非致命目录差异仍继续汇总，不会提前结束。
    try compareExpectedDirs(allocator, manifest.dirs, &observation, &report, options.cancellation);
    // 最后反向检查本地新增条目，和清单条目缺失形成完整报告。
    try Observation.compareAddedEntries(allocator, manifest, &observation, &report);

    // 并行回调只覆盖普通文件；全部分支汇总后再发布一次完整快照，不能让链接或目录差异被漏掉。
    reportFinalProgress(options, &report, manifest.files.len);

    observation.deinit(allocator);
    return report;
}

/// 根据完整报告重新分类普通文件和其它条目，确保链接、目录及新增项不会只出现在报告中而不计入其它。
fn reportFinalProgress(options: ValidateOptions, report: *const Report, total_files: usize) void {
    var consistent_files: usize = 0;
    var modified_files: usize = 0;
    var missing_files: usize = 0;
    var other_files: usize = 0;

    for (report.results.items) |result| {
        switch (result.kind) {
            .file_matched => consistent_files += 1,
            .file_size_mismatch,
            .file_hash_mismatch,
            .file_type_changed,
            .symlink_type_changed,
            .link_target_changed,
            => modified_files += 1,
            .file_missing => missing_files += 1,
            .dir_matched,
            .symlink_matched,
            => {},
            .dir_missing,
            .file_added,
            .dir_added,
            .symlink_missing,
            .symlink_added,
            .read_error,
            => other_files += 1,
        }
    }

    reportFileProgress(options, consistent_files, modified_files, missing_files, other_files, total_files);
}

/// 遍历游戏目录并建立排除规则后的文件、目录、符号链接观察快照。
fn observeEntries(
    allocator: Allocator,
    io: Io,
    root: Io.Dir,
    excludes: []const []const u8,
    observation: *Observation,
    cancellation: ?*Cancellation,
) Error!void {
    var walker = try root.walk(allocator);
    defer walker.deinit();

    // 目录迭代失败不是条目缺失，而是无法继续得到可靠比对结果。
    while (walker.next(io) catch return error.UnableToTraverse) |entry| {
        // 用户停止后不再创建新的观察条目；已遍历内容会随 errdefer 和 observation.deinit 清理。
        if (cancellation) |cancel| {
            if (cancel.isCancelled()) return error.OperationCancelled;
        }
        // 路径规范化失败属于无效扫描条目，而不是把缺失条目静默漏掉。
        const relative = relative_path.normalizeRelative(allocator, entry.path) catch {
            return error.InvalidScanEntry;
        };
        errdefer allocator.free(relative);

        if (isExcluded(relative, excludes) catch return error.InvalidExclude) {
            allocator.free(relative);
            continue;
        }

        // walk 已经给出条目类型；按类型分别保存，不能在遍历时跟随符号链接读取外部内容。
        switch (entry.kind) {
            .directory => try observation.dirs.append(allocator, relative),
            .file => {
                const stat = root.statFile(io, entry.path, .{ .follow_symlinks = false }) catch {
                    allocator.free(relative);
                    continue;
                };
                try observation.files.append(allocator, .{
                    .path = relative,
                    .size = stat.size,
                });
            },
            .sym_link => {
                var target_buffer: [4096]u8 = undefined;
                const target_length = entry.dir.readLink(io, entry.basename, &target_buffer) catch {
                    allocator.free(relative);
                    continue;
                };
                const target = try allocator.dupe(u8, target_buffer[0..target_length]);
                errdefer allocator.free(target);
                for (target) |*byte| {
                    if (byte.* == '\\') byte.* = '/';
                }
                try observation.symlinks.append(allocator, .{
                    .path = relative,
                    .target = target,
                });
            },
            else => allocator.free(relative),
        }
    }
}

/// 按清单逐项检查普通文件：先比较尺寸，尺寸一致时才并行计算摘要。
fn compareExpectedFiles(
    allocator: Allocator,
    io: Io,
    root: Io.Dir,
    expected_files: []const Manifest.FileEntry,
    observation: *Observation,
    report: *Report,
    workers: usize,
    options: ValidateOptions,
) Error!bool {
    // 哈希任务只为尺寸一致的普通文件创建，任务和槽位数量不会推导线程数。
    var tasks: std.ArrayList(parallel.Task) = .empty;
    errdefer tasks.deinit(allocator);
    var consistent_files: usize = 0;
    var modified_files: usize = 0;
    var missing_files: usize = 0;
    var other_files: usize = 0;

    for (expected_files) |expected| {
        if (findObservedFile(observation.files.items, expected.path)) |actual| {
            // 尺寸不一致是致命差异：记录后立即结束，不再创建其他哈希任务。
            if (actual.size != expected.size) {
                try report.appendResult(allocator, .file_size_mismatch, expected.path, null, null);
                modified_files += 1;
                reportFileProgress(options, consistent_files, modified_files, missing_files, other_files, expected_files.len);
                continue;
            }
            const expected_hash = decodeHash(expected.hash) catch return error.InvalidDigest;
            try tasks.append(allocator, .{
                .root_dir = root,
                .relative = expected.path,
                .expected_hash = expected_hash,
            });
            // 同一路径若是目录或符号链接，不把它误判为普通文件缺失。
        } else if (findPath(observation.dirs.items, expected.path) != null or
            findSymlink(observation.symlinks.items, expected.path) != null)
        {
            try report.appendResult(allocator, .file_type_changed, expected.path, null, null);
            modified_files += 1;
            reportFileProgress(options, consistent_files, modified_files, missing_files, other_files, expected_files.len);
        } else {
            try report.appendResult(allocator, .file_missing, expected.path, null, null);
            missing_files += 1;
            reportFileProgress(options, consistent_files, modified_files, missing_files, other_files, expected_files.len);
        }
    }

    if (tasks.items.len == 0) {
        tasks.deinit(allocator);
        return false;
    }

    // 并行线程数直接来自调用参数，任务数量只决定任务和槽位数组。
    const worker_count = workers;
    // 每个任务对应一个槽位；槽位只由工作线程写入，合并时统一读取。
    const slots = try allocator.alloc(parallel.Slot, tasks.items.len);
    defer allocator.free(slots);
    @memset(slots, .{});

    var parallel_progress = ParallelProgressContext{
        .external = options.progress,
        .consistent_files = consistent_files,
        .modified_files = modified_files,
        .missing_files = missing_files,
        .other_files = other_files,
        .total_files = expected_files.len,
    };

    try parallel.run(
        allocator,
        io,
        tasks.items,
        slots,
        worker_count,
        options.cancellation,
        .{
            .callback = ParallelProgressContext.callback,
            .context = @ptrCast(&parallel_progress),
        },
    );
    consistent_files = parallel_progress.consistent_files;
    modified_files = parallel_progress.modified_files;
    missing_files = parallel_progress.missing_files;
    other_files = parallel_progress.other_files;

    var fatal = false;
    for (slots, 0..) |slot, index| {
        if (slot.hash_mismatch) {
            try report.appendResult(allocator, .file_hash_mismatch, tasks.items[index].relative, null, null);
            fatal = true;
        } else if (slot.err) |err| {
            if (err != error.OperationCancelled) {
                try report.appendResult(allocator, .read_error, tasks.items[index].relative, null, null);
                fatal = true;
            }
        } else {
            // 摘要未差异且无读取错误，说明尺寸和摘要都符合清单。
            try report.appendResult(allocator, .file_matched, tasks.items[index].relative, null, null);
        }
    }
    freeHashSlots(allocator, slots);
    tasks.deinit(allocator);
    return fatal;
}

/// 按清单逐项检查目录存在性；同一路径若是文件或链接则报告类型变化。
fn compareExpectedDirs(
    allocator: Allocator,
    expected_dirs: []const []const u8,
    observation: *Observation,
    report: *Report,
    cancellation: ?*Cancellation,
) Error!void {
    for (expected_dirs) |expected| {
        //目录差异汇总同样在用户停止后立即退出，避免为已取消任务继续分配报告条目。
        if (cancellation) |cancel| {
            if (cancel.isCancelled()) return error.OperationCancelled;
        }
        if (findPath(observation.dirs.items, expected) != null) {
            try report.appendResult(allocator, .dir_matched, expected, null, null);
            continue;
        }
        if (findObservedFile(observation.files.items, expected) != null or
            findSymlink(observation.symlinks.items, expected) != null)
        {
            try report.appendResult(allocator, .file_type_changed, expected, null, null);
        } else {
            try report.appendResult(allocator, .dir_missing, expected, null, null);
        }
    }
}

/// 按清单逐项检查符号链接存在性和规范化目标；变成普通文件时视为致命类型变化。
fn compareExpectedSymlinks(
    allocator: Allocator,
    expected_links: []const Manifest.SymlinkEntry,
    observation: *Observation,
    report: *Report,
    cancellation: ?*Cancellation,
) Error!bool {
    for (expected_links) |expected| {
        //符号链接比较不读取文件内容，但仍需响应停止请求，避免继续无意义的报告汇总。
        if (cancellation) |cancel| {
            if (cancel.isCancelled()) return error.OperationCancelled;
        }
        if (findSymlink(observation.symlinks.items, expected.path)) |actual| {
            if (!std.mem.eql(u8, actual.target, expected.target)) {
                try report.appendResult(allocator, .link_target_changed, expected.path, expected.target, actual.target);
            } else {
                // 链接已存在且规范化目标完全一致，记录为通过项。
                try report.appendResult(allocator, .symlink_matched, expected.path, null, null);
            }
        } else if (findObservedFile(observation.files.items, expected.path) != null) {
            try report.appendResult(allocator, .symlink_type_changed, expected.path, null, null);
        } else if (findPath(observation.dirs.items, expected.path) != null) {
            try report.appendResult(allocator, .symlink_type_changed, expected.path, null, null);
        } else {
            try report.appendResult(allocator, .symlink_missing, expected.path, null, null);
        }
    }
    return false;
}

/// 所有阶段统一报告已完成和总任务数；百分比只由需要显示进度的调用方计算。
/// 百分比由扫描任务层根据已完成数和已知总数计算；调用方只接收 0 到 100 的结果。
fn reportFileProgress(
    options: ValidateOptions,
    consistent_files: usize,
    modified_files: usize,
    missing_files: usize,
    other_files: usize,
    total_files: usize,
) void {
    if (options.progress) |progress| {
        progress.callback(progress.context, .{
            .consistent_files = consistent_files,
            .modified_files = modified_files,
            .missing_files = missing_files,
            .other_files = other_files,
            .total_files = total_files,
        });
    }
}

/// 成功槽位保存独立摘要文件条目；合并报告后统一释放其路径、类型和摘要文本。
fn freeHashSlots(allocator: Allocator, slots: []parallel.Slot) void {
    for (slots) |slot| {
        if (slot.file) |file| {
            allocator.free(file.path);
            allocator.free(file.type);
            allocator.free(file.hash);
        }
    }
}

/// 使用现成 glob 库匹配排除规则；解析失败收敛为 InvalidExclude。
pub fn isExcluded(relative: []const u8, excludes: []const []const u8) error{InvalidExclude}!bool {
    // 无斜杠模式按库约定匹配任意层级的文件名；有斜杠模式按规范化相对路径匹配。
    for (excludes) |pattern| {
        if (std.mem.indexOfScalar(u8, pattern, '/') == null) {
            const basename = std.fs.path.basename(relative);
            // 无斜杠模式约定匹配任意目录层级中的文件名。
            if (libglob.match(pattern, basename, .{}) catch return error.InvalidExclude) return true;
        }
        // 有斜杠模式按规范化相对路径匹配，并启用 pathname 分隔符语义。
        if (libglob.match(pattern, relative, .{ .pathname = true }) catch return error.InvalidExclude) return true;

        // saves/** 需要同时排除目录自身和该目录下全部后代，libglob 的普通匹配不足以表达这点。
        if (std.mem.endsWith(u8, pattern, "/**")) {
            const prefix = pattern[0 .. pattern.len - 3];
            if (std.mem.eql(u8, relative, prefix) or
                (relative.len > prefix.len and
                    std.mem.startsWith(u8, relative, prefix) and relative[prefix.len] == '/'))
            {
                return true;
            }
        }
    }
    return false;
}
