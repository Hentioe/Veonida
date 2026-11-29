const std = @import("std");
const libglob = @import("libglob");

pub const ExcludeError = error{InvalidExclude};

/// 使用现成 glob 库解析排除规则，不在项目内手写通配符语义。
pub fn isExcluded(relative: []const u8, excludes: []const []const u8) ExcludeError!bool {
    for (excludes) |pattern| {
        // 无斜杠模式约定匹配任意目录层级中的文件名。
        if (std.mem.indexOfScalar(u8, pattern, '/') == null) {
            const basename = std.fs.path.basename(relative);
            if (libglob.match(pattern, basename, .{}) catch return error.InvalidExclude) return true;
        }

        // 有斜杠模式按规范化相对路径匹配，并启用 pathname 分隔符语义。
        if (libglob.match(pattern, relative, .{ .pathname = true }) catch return error.InvalidExclude) return true;

        // saves/** 同时排除目录自身和目录下的所有条目。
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
