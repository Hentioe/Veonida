const std = @import("std");
const Allocator = std.mem.Allocator;
const Blake3 = std.crypto.hash.Blake3;

/// 单个 Merkle 叶子只保存清单中参与根哈希的确定字段。
/// 文件哈希以原始 32 字节存储，避免字符串大小写或十六进制表示影响根哈希。
pub const Leaf = struct {
    path: []const u8,
    size: u64,
    hash: [32]u8,
};

const leaf_domain = "leaf";
const parent_domain = "parent";
const empty_domain = "empty";

/// 按规范化路径排序文件条目，然后构造 Merkle 根并返回带算法前缀的文本。
/// 奇数层保留末尾节点；叶子哈希和父节点哈希使用不同领域前缀，防止类型混淆。
pub fn calculate(allocator: Allocator, leaves: []const Leaf) ![]u8 {
    if (leaves.len == 0) {
        return try formatDigest(allocator, hashBytes(empty_domain));
    }

    // 使用副本排序是为了不改变调用方提供的清单条目顺序，根哈希仍保持确定性。
    const sorted = try allocator.alloc(Leaf, leaves.len);
    defer allocator.free(sorted);
    @memcpy(sorted, leaves);
    sortByPath(sorted);

    var level = try allocator.alloc([32]u8, sorted.len);
    errdefer allocator.free(level);

    for (sorted, 0..) |leaf, index| {
        level[index] = hashLeaf(leaf);
    }

    var level_len = sorted.len;
    while (level_len > 1) {
        const next_len = (level_len + 1) / 2;
        var next = try allocator.alloc([32]u8, next_len);

        var index: usize = 0;
        while (index + 1 < level_len) : (index += 2) {
            next[index / 2] = hashParent(level[index], level[index + 1]);
        }

        // 奇数节点提升到上一层，不复制、拼接或重新哈希它。
        if (level_len % 2 == 1) {
            next[next_len - 1] = level[level_len - 1];
        }

        allocator.free(level);
        level = next;
        level_len = next_len;
    }

    const result = try formatDigest(allocator, level[0]);
    allocator.free(level);
    return result;
}

fn sortByPath(leaves: []Leaf) void {
    for (1..leaves.len) |index| {
        const current = leaves[index];
        var insert_index = index;
        while (insert_index > 0 and isPathLess(current.path, leaves[insert_index - 1].path)) {
            leaves[insert_index] = leaves[insert_index - 1];
            insert_index -= 1;
        }
        leaves[insert_index] = current;
    }
}

fn isPathLess(left: []const u8, right: []const u8) bool {
    return std.mem.lessThan(u8, left, right);
}

fn hashLeaf(leaf: Leaf) [32]u8 {
    var hasher = Blake3.init(.{});
    hasher.update(leaf_domain);

    // 通过固定长度和固定字节序编码，避免长度相同前缀的歧义。
    var size_bytes: [8]u8 = undefined;
    std.mem.writeInt(u64, &size_bytes, leaf.size, .big);
    hasher.update(&size_bytes);

    var path_length: [8]u8 = undefined;
    std.mem.writeInt(u64, &path_length, leaf.path.len, .big);
    hasher.update(&path_length);
    hasher.update(leaf.path);
    hasher.update(&leaf.hash);

    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    return digest;
}

fn hashParent(left: [32]u8, right: [32]u8) [32]u8 {
    var hasher = Blake3.init(.{});
    hasher.update(parent_domain);
    hasher.update(&left);
    hasher.update(&right);

    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    return digest;
}

fn hashBytes(input: []const u8) [32]u8 {
    var digest: [32]u8 = undefined;
    Blake3.hash(input, &digest, .{});
    return digest;
}

fn formatDigest(allocator: Allocator, digest: [32]u8) ![]u8 {
    const encoded = std.fmt.bytesToHex(digest, .lower);
    var result = try allocator.alloc(u8, 75);
    @memcpy(result[0..11], "blake3-256:");
    @memcpy(result[11..], &encoded);
    return result;
}

test "empty root has a fixed domain separated representation" {
    const root = try calculate(std.testing.allocator, &.{});
    defer std.testing.allocator.free(root);

    try std.testing.expectEqualStrings("blake3-256:", root[0..11]);
    try std.testing.expectEqual(@as(usize, 75), root.len);
}

test "root sorting makes leaf order irrelevant" {
    const first_hash: [32]u8 = @splat(0x11);
    const second_hash: [32]u8 = @splat(0x22);
    const forward = [_]Leaf{
        .{ .path = "a.txt", .size = 10, .hash = first_hash },
        .{ .path = "b.txt", .size = 20, .hash = second_hash },
    };
    const reverse = [_]Leaf{
        .{ .path = "b.txt", .size = 20, .hash = second_hash },
        .{ .path = "a.txt", .size = 10, .hash = first_hash },
    };

    const forward_root = try calculate(std.testing.allocator, &forward);
    defer std.testing.allocator.free(forward_root);
    const reverse_root = try calculate(std.testing.allocator, &reverse);
    defer std.testing.allocator.free(reverse_root);

    try std.testing.expectEqualStrings(forward_root, reverse_root);
}
