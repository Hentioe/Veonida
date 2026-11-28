const std = @import("std");
const gta = @import("GTA_Validator");
const relative_path = gta.relative_path;

test "normalize converts Windows separators" {
    const allocator = std.testing.allocator;
    const normalized = try relative_path.normalizeRelative(allocator, "data\\textures\\road.dds");
    defer allocator.free(normalized);

    try std.testing.expectEqualStrings("data/textures/road.dds", normalized);
}

test "reject unsafe manifest paths" {
    try std.testing.expectError(error.AbsolutePath, relative_path.validateRelative("/tmp/game.exe"));
    try std.testing.expectError(error.AbsolutePath, relative_path.validateRelative("C:/game.exe"));
    try std.testing.expectError(error.ParentSegment, relative_path.validateRelative("data/../game.exe"));
    try std.testing.expectError(error.EmptySegment, relative_path.validateRelative("data//game.exe"));
    try std.testing.expectError(error.NativeSeparator, relative_path.validateRelative("data\\game.exe"));
}
