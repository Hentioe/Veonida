const std = @import("std");
const veonida = @import("veonida");
const merkle_root = veonida.merkle_root;

test "empty root has a fixed domain separated representation" {
    const root = try merkle_root.calculate(std.testing.allocator, &.{});
    defer std.testing.allocator.free(root);

    try std.testing.expectEqualStrings("blake3-256:", root[0..11]);
    try std.testing.expectEqual(@as(usize, 75), root.len);
}

test "root sorting makes leaf order irrelevant" {
    const first_hash: [32]u8 = @splat(0x11);
    const second_hash: [32]u8 = @splat(0x22);
    const forward = [_]merkle_root.Leaf{
        .{ .path = "a.txt", .size = 10, .hash = first_hash },
        .{ .path = "b.txt", .size = 20, .hash = second_hash },
    };
    const reverse = [_]merkle_root.Leaf{
        .{ .path = "b.txt", .size = 20, .hash = second_hash },
        .{ .path = "a.txt", .size = 10, .hash = first_hash },
    };

    const forward_root = try merkle_root.calculate(std.testing.allocator, &forward);
    defer std.testing.allocator.free(forward_root);
    const reverse_root = try merkle_root.calculate(std.testing.allocator, &reverse);
    defer std.testing.allocator.free(reverse_root);

    try std.testing.expectEqualStrings(forward_root, reverse_root);
}
