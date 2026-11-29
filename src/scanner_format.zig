const std = @import("std");
const Allocator = std.mem.Allocator;
const manifest_api = @import("manifest.zig");
const merkle_root = @import("merkle_root.zig");

/// 并行哈希完成后统一排序，保证清单顺序不受工作线程领取任务的速度影响。
pub fn sortFiles(files: *std.ArrayList(manifest_api.FileEntry)) void {
    std.mem.sort(manifest_api.FileEntry, files.items, {}, compareFiles);
}

pub fn sortSymlinks(symlinks: *std.ArrayList(manifest_api.SymlinkEntry)) void {
    std.mem.sort(manifest_api.SymlinkEntry, symlinks.items, {}, compareSymlinks);
}

pub fn sortDirs(dirs: *std.ArrayList([]const u8)) void {
    std.mem.sort([]const u8, dirs.items, {}, compareDirs);
}

pub fn calculateRootHash(
    allocator: Allocator,
    files: []const manifest_api.FileEntry,
) ![]u8 {
    const leaves = try allocator.alloc(merkle_root.Leaf, files.len);
    defer allocator.free(leaves);

    var leaf_count: usize = 0;
    for (files) |file| {
        if (!std.mem.eql(u8, file.type, "file")) continue;

        var hash: [32]u8 = undefined;
        const decoded = try std.fmt.hexToBytes(&hash, file.hash[11..]);
        if (decoded.len != hash.len) return error.OutOfMemory;

        leaves[leaf_count] = .{ .path = file.path, .size = file.size, .hash = hash };
        leaf_count += 1;
    }

    return try merkle_root.calculate(allocator, leaves[0..leaf_count]);
}

fn compareSymlinks(_: void, left: manifest_api.SymlinkEntry, right: manifest_api.SymlinkEntry) bool {
    return std.mem.lessThan(u8, left.path, right.path);
}

fn compareFiles(_: void, left: manifest_api.FileEntry, right: manifest_api.FileEntry) bool {
    return std.mem.lessThan(u8, left.path, right.path);
}

fn compareDirs(_: void, left: []const u8, right: []const u8) bool {
    return std.mem.lessThan(u8, left, right);
}
