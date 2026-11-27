const std = @import("std");
const Allocator = std.mem.Allocator;

/// 将扫描过程中读取到的相对路径转换为清单使用的统一文本格式。
/// Windows 的反斜杠会在这里转换为 `/`；绝对路径、`..`、重复分隔符和空路径均视为无效输入。
pub fn normalizeRelative(allocator: Allocator, input: []const u8) ![]u8 {
    if (input.len == 0) return error.EmptyPath;

    // 扫描器可能直接获得平台原生分隔符，因此先复制并统一转换，避免清单因运行平台而变化。
    const translated = try allocator.alloc(u8, input.len);
    errdefer allocator.free(translated);
    for (input, 0..) |byte, index| {
        translated[index] = if (byte == '\\') '/' else byte;
    }

    try validateRelative(translated);
    return translated;
}

/// 验证已经规范化的清单路径；清单中不得再出现平台原生反斜杠。
/// 这个函数不负责去除合法文本中的空格或其他字符，文件名中的空格仍应原样保留。
pub fn validateRelative(path: []const u8) !void {
    if (path.len == 0) return error.EmptyPath;
    if (path[0] == '/') return error.AbsolutePath;

    // Windows 卷路径即使没有反斜杠，形如 `C:/...` 仍必须拒绝。
    if (path.len >= 3 and isAsciiLetter(path[0]) and path[1] == ':' and path[2] == '/') {
        return error.AbsolutePath;
    }

    var segment_start: usize = 0;
    var has_segment = false;
    for (path, 0..) |byte, index| {
        if (byte == '\\') return error.NativeSeparator;
        if (byte != '/') continue;

        try validateSegment(path[segment_start..index]);
        segment_start = index + 1;
        has_segment = true;
    }

    // 末尾有空字符意味着存在重复或尾随分隔符；当前循环也把它交给同一段校验逻辑处理。
    try validateSegment(path[segment_start..]);
    if (!has_segment and path.len == 0) return error.EmptyPath;
}

fn validateSegment(segment: []const u8) !void {
    if (segment.len == 0) return error.EmptySegment;
    if (std.mem.eql(u8, segment, ".")) return error.DotSegment;
    if (std.mem.eql(u8, segment, "..")) return error.ParentSegment;
}

fn isAsciiLetter(byte: u8) bool {
    return (byte >= 'A' and byte <= 'Z') or (byte >= 'a' and byte <= 'z');
}

test "normalize converts Windows separators" {
    const allocator = std.testing.allocator;
    const normalized = try normalizeRelative(allocator, "data\\textures\\road.dds");
    defer allocator.free(normalized);

    try std.testing.expectEqualStrings("data/textures/road.dds", normalized);
}

test "reject unsafe manifest paths" {
    try std.testing.expectError(error.AbsolutePath, validateRelative("/tmp/game.exe"));
    try std.testing.expectError(error.AbsolutePath, validateRelative("C:/game.exe"));
    try std.testing.expectError(error.ParentSegment, validateRelative("data/../game.exe"));
    try std.testing.expectError(error.EmptySegment, validateRelative("data//game.exe"));
    try std.testing.expectError(error.NativeSeparator, validateRelative("data\\game.exe"));
}
