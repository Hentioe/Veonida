const std = @import("std");
const Allocator = std.mem.Allocator;
const parallel = @import("../parallel.zig");
const Manifest = @import("../Manifest.zig");
const Report = @import("Report.zig");
const Self = @This();

/// 观察快照只保存验证新增条目所需的最小本地信息，不保存文件摘要。
pub const ObservedFile = struct { path: []const u8, size: u64 };

/// 三个数组分别保存普通文件、目录和符号链接，类型冲突才可以准确区分。
files: std.ArrayList(ObservedFile),
dirs: std.ArrayList([]const u8),
symlinks: std.ArrayList(Manifest.SymlinkEntry),

/// 逐一释放规范化路径、目录文本、链接路径和链接目标。
pub fn deinit(self: *Self, allocator: Allocator) void {
    for (self.files.items) |file| allocator.free(file.path);
    self.files.deinit(allocator);
    for (self.dirs.items) |dir| allocator.free(dir);
    self.dirs.deinit(allocator);
    for (self.symlinks.items) |link| {
        allocator.free(link.path);
        allocator.free(link.target);
    }
    self.symlinks.deinit(allocator);
}

/// 解码固定前缀后的摘要；长度或字符错误统一收敛为 InvalidDigest。
pub fn decodeHash(hash: []const u8) error{InvalidDigest}![32]u8 {
    var result: [32]u8 = undefined;
    _ = std.fmt.hexToBytes(&result, hash[11..]) catch return error.InvalidDigest;
    return result;
}

/// 汇总并行槽位时先检查摘要差异，再检查 I/O 错误，任一种致命状态都会结束验证。
pub fn collectHashSlots(
    allocator: Allocator,
    tasks: []const parallel.Task,
    slots: []parallel.Slot,
    report: *Report,
) Allocator.Error!bool {
    for (slots, 0..) |slot, index| {
        if (slot.hash_mismatch) {
            try report.appendResult(allocator, .file_hash_mismatch, tasks[index].relative, null, null);
            freeSlots(allocator, slots);
            return true;
        }
    }

    for (slots, 0..) |slot, index| {
        if (slot.err) |err| {
            if (err == error.OperationCancelled) continue;
            try report.appendResult(allocator, .read_error, tasks[index].relative, null, null);
            freeSlots(allocator, slots);
            return true;
        }
    }

    freeSlots(allocator, slots);
    return false;
}

/// 反向检查本地观察快照中哪些条目不在清单中，分别报告新增文件、目录或符号链接。
pub fn compareAddedEntries(
    allocator: Allocator,
    manifest: Manifest,
    observation: *Self,
    report: *Report,
) Allocator.Error!void {
    for (observation.files.items) |file| {
        if (findFile(manifest.files, file.path) == null and
            findPath(manifest.dirs, file.path) == null and
            findSymlink(manifest.symlinks, file.path) == null)
        {
            try report.appendResult(allocator, .file_added, file.path, null, null);
        }
    }
    for (observation.dirs.items) |dir| {
        if (findPath(manifest.dirs, dir) == null and
            findFile(manifest.files, dir) == null and
            findSymlink(manifest.symlinks, dir) == null)
        {
            try report.appendResult(allocator, .dir_added, dir, null, null);
        }
    }
    for (observation.symlinks.items) |link| {
        if (findSymlink(manifest.symlinks, link.path) == null and
            findFile(manifest.files, link.path) == null and
            findPath(manifest.dirs, link.path) == null)
        {
            try report.appendResult(allocator, .symlink_added, link.path, null, null);
        }
    }
}

/// 线性查找只比较规范化路径，不读取文件内容，不依赖排序索引。
pub fn findObservedFile(files: []const ObservedFile, path: []const u8) ?ObservedFile {
    for (files) |file| {
        if (std.mem.eql(u8, file.path, path)) return file;
    }
    return null;
}

/// 查找清单中的普通文件条目；找到时返回原切片引用供后续比较。
pub fn findFile(files: []const Manifest.FileEntry, path: []const u8) ?Manifest.FileEntry {
    for (files) |file| {
        if (std.mem.eql(u8, file.path, path)) return file;
    }
    return null;
}

/// 查找清单中的符号链接条目；目标文本在调用方中继续比较。
pub fn findSymlink(symlinks: []const Manifest.SymlinkEntry, path: []const u8) ?Manifest.SymlinkEntry {
    for (symlinks) |symlink| {
        if (std.mem.eql(u8, symlink.path, path)) return symlink;
    }
    return null;
}

/// 查找目录或任意规范化路径集合中的精确路径。
pub fn findPath(paths: []const []const u8, path: []const u8) ?[]const u8 {
    for (paths) |candidate| {
        if (std.mem.eql(u8, candidate, path)) return candidate;
    }
    return null;
}

/// 释放成功槽位中的临时扫描格式文本。
fn freeSlots(allocator: Allocator, slots: []parallel.Slot) void {
    for (slots) |slot| {
        if (slot.file) |file| {
            allocator.free(file.path);
            allocator.free(file.type);
            allocator.free(file.hash);
        }
    }
}
