const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const libglob = @import("libglob");
const Manifest = @import("Manifest.zig");
const relative_path = @import("relative_path.zig");
const parallel = @import("parallel.zig");
const Report = @import("validator/Report.zig");
const Observation = @import("validator/Observation.zig");

pub const IssueKind = Report.IssueKind;
pub const IssueSeverity = Report.IssueSeverity;
pub const Issue = Report.Issue;
pub const ReportStatus = Report.Status;
const appendIssue = Report.appendIssue;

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

/// 验证并行参数由调用方显式提供，不根据清单条目数量推算线程数。
pub const ValidateOptions = struct {
    workers: usize = 4,
};

const findObservedFile = Observation.findObservedFile;
const findSymlink = Observation.findSymlink;
const findPath = Observation.findPath;
const decodeHash = Observation.decodeHash;
const collectHashSlots = Observation.collectHashSlots;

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
    try Manifest.validate(allocator, manifest);

    // 报告先创建空数组；errdefer 会释放已分配的 report 字符串和数组，避免失败后泄漏。
    var report = Report{ .issues = .empty };
    errdefer report.deinit(allocator);

    var root = Io.Dir.cwd().openDir(io, root_path, .{
        .iterate = true,
        .follow_symlinks = false,
    }) catch {
        // 根目录无法打开属于读取错误报告，不伪装成清单校验成功后的逐项缺失。
        try report.appendIssue(allocator, .read_error, root_path, null, null);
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
    try observeEntries(allocator, io, root, manifest.excludes, &observation);

    // 链接变成普通文件是致命前置问题；先检查可避免启动哈希任务后才发现类型冲突。
    if (try compareExpectedSymlinks(allocator, manifest.symlinks, &observation, &report)) {
        observation.deinit(allocator);
        return report;
    }

    // 尺寸不一致同样是致命前置问题，发现后立即结束，不继续目录和新增项比对。
    if (try compareExpectedFiles(allocator, io, root, manifest.files, &observation, &report, options.workers)) {
        observation.deinit(allocator);
        return report;
    }

    // 非致命目录差异仍继续汇总，不会提前结束。
    try compareExpectedDirs(allocator, manifest.dirs, &observation, &report);
    // 最后反向检查本地新增条目，和清单条目缺失形成完整报告。
    try Observation.compareAddedEntries(allocator, manifest, &observation, &report);

    observation.deinit(allocator);
    return report;
}

/// 遍历游戏目录并建立排除规则后的文件、目录、符号链接观察快照。
fn observeEntries(
    allocator: Allocator,
    io: Io,
    root: Io.Dir,
    excludes: []const []const u8,
    observation: *Observation,
) Error!void {
    var walker = try root.walk(allocator);
    defer walker.deinit();

    // 目录迭代失败不是条目缺失，而是无法继续得到可靠比对结果。
    while (walker.next(io) catch return error.UnableToTraverse) |entry| {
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
) Error!bool {
    // 哈希任务只为尺寸一致的普通文件创建，任务和槽位数量不会推导线程数。
    var tasks: std.ArrayList(parallel.Task) = .empty;
    errdefer tasks.deinit(allocator);

    for (expected_files) |expected| {
        if (findObservedFile(observation.files.items, expected.path)) |actual| {
            // 尺寸不一致是致命差异：记录后立即结束，不再创建其他哈希任务。
            if (actual.size != expected.size) {
                try report.appendIssue(allocator, .file_size_mismatch, expected.path, null, null);
                tasks.deinit(allocator);
                return true;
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
            try report.appendIssue(allocator, .file_type_changed, expected.path, null, null);
        } else {
            try report.appendIssue(allocator, .file_missing, expected.path, null, null);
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
    try parallel.run(allocator, io, tasks.items, slots, worker_count);

    const fatal = try collectHashSlots(allocator, tasks.items, slots, report);
    tasks.deinit(allocator);
    return fatal;
}

/// 按清单逐项检查目录存在性；同一路径若是文件或链接则报告类型变化。
fn compareExpectedDirs(
    allocator: Allocator,
    expected_dirs: []const []const u8,
    observation: *Observation,
    report: *Report,
) Error!void {
    for (expected_dirs) |expected| {
        if (findPath(observation.dirs.items, expected) != null) continue;
        if (findObservedFile(observation.files.items, expected) != null or
            findSymlink(observation.symlinks.items, expected) != null)
        {
            try report.appendIssue(allocator, .file_type_changed, expected, null, null);
        } else {
            try report.appendIssue(allocator, .dir_missing, expected, null, null);
        }
    }
}

/// 按清单逐项检查符号链接存在性和规范化目标；变成普通文件时视为致命类型变化。
fn compareExpectedSymlinks(
    allocator: Allocator,
    expected_links: []const Manifest.SymlinkEntry,
    observation: *Observation,
    report: *Report,
) Error!bool {
    for (expected_links) |expected| {
        if (findSymlink(observation.symlinks.items, expected.path)) |actual| {
            if (!std.mem.eql(u8, actual.target, expected.target)) {
                try report.appendIssue(allocator, .link_target_changed, expected.path, expected.target, actual.target);
            }
        } else if (findObservedFile(observation.files.items, expected.path) != null) {
            try report.appendIssue(allocator, .symlink_type_changed, expected.path, null, null);
            return true;
        } else if (findPath(observation.dirs.items, expected.path) != null) {
            try report.appendIssue(allocator, .symlink_type_changed, expected.path, null, null);
        } else {
            try report.appendIssue(allocator, .symlink_missing, expected.path, null, null);
        }
    }
    return false;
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
