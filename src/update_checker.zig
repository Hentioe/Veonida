const std = @import("std");

const Allocator = std.mem.Allocator;
const Io = std.Io;

/// GitHub Releases API 的稳定发布接口；通过 latest 端点只读取最新正式版本。
/// 仓库地址固定为 Hentioe/Veonida，以避免调用方拼接错误或使用不受控的仓库地址。
pub const releases_url = "https://api.github.com/repos/Hentioe/Veonida/releases/latest";

/// 检查更新的公开结果。
/// latest_version 是由调用方分配器复制的独立字符串，调用方不再使用时必须调用 deinit。
pub const Result = struct {
    has_update: bool,
    latest_version: []const u8,

    pub fn deinit(self: *Result, gpa: Allocator) void {
        // 返回字符串必须由公开方法统一释放，避免接收方误以为它与 JSON 解析缓冲区共享生命周期。
        gpa.free(self.latest_version);
        self.latest_version = "";
    }
};

/// 异步检查完成后返回的简化状态；错误保留真实错误集，方便日志和用户提示区分失败原因。
pub const AsyncStatus = union(enum) {
    ok: Result,
    err: anyerror,
};

/// 异步回调在工作线程执行完网络请求后调用。
/// 若回调修改 nanoui 状态，调用方必须先通过 nanoui.App.onMain 投递回主线程。
pub const Callback = *const fn (*anyopaque, *const AsyncStatus) callconv(.c) void;

/// 阻塞检查是否存在新版本。
/// 函数会等待 HTTP 响应，因此只适合 CLI 或明确允许阻塞的调用场景，UI 应使用异步入口。
pub fn checkForUpdate(gpa: Allocator, io: Io, current_version: []const u8) !Result {
    if (isDevelopmentVersion(current_version)) {
        return .{ .has_update = false, .latest_version = "" };
    }

    const body = try fetchReleaseJson(gpa, io) orelse
        return .{ .has_update = false, .latest_version = "" };
    defer gpa.free(body);

    const parsed = try std.json.parseFromSlice(
        Release,
        gpa,
        body,
        .{ .ignore_unknown_fields = true },
    );
    defer parsed.deinit();

    // 最新 tag 与解析后的 JSON 之间没有额外格式转换；返回副本供调用方读取后释放。
    const latest_version = try gpa.dupe(u8, parsed.value.tag_name);
    errdefer gpa.free(latest_version);

    return .{
        .has_update = isNewerVersion(current_version, latest_version),
        .latest_version = latest_version,
    };
}

/// 以工作线程执行阻塞检查，避免 UI 消息循环等待网络。
/// 成功时 callback 收到独立分配的 latest_version；失败时收到真实错误。
pub fn checkForUpdateAsync(
    gpa: Allocator,
    io: Io,
    current_version: []const u8,
    context: *anyopaque,
    callback: Callback,
) !void {
    if (isDevelopmentVersion(current_version)) {
        const status = AsyncStatus{ .ok = .{ .has_update = false, .latest_version = "" } };
        callback(context, &status);
        return;
    }

    const task = try gpa.create(AsyncTask);
    task.* = .{
        .gpa = gpa,
        .io = io,
        .current_version = current_version,
        .context = context,
        .callback = callback,
    };

    // 构建选项中的当前版本是静态字符串，不由任务分配，因此线程只负责释放任务对象。
    const thread = std.Thread.spawn(.{}, runAsyncTask, .{task}) catch {
        gpa.destroy(task);
        return error.UnableToSpawnUpdateThread;
    };
    thread.detach();
}

const Release = struct {
    tag_name: []const u8,
};

const AsyncTask = struct {
    gpa: Allocator,
    io: Io,
    current_version: []const u8,
    context: *anyopaque,
    callback: Callback,
};

fn runAsyncTask(task: *AsyncTask) void {
    defer task.gpa.destroy(task);

    const status: AsyncStatus = if (checkForUpdate(
        task.gpa,
        task.io,
        task.current_version,
    )) |result| .{ .ok = result } else |err| .{ .err = err };

    // 回调负责决定是否继续投递到 nanoui 主线程；状态通过指针传递，以满足 C 回调的稳定布局约束。
    task.callback(task.context, &status);
}

/// 开发版本以 -dev 为后缀，表示当前代码正在开发，不应发起正式发布检查。
pub fn isDevelopmentVersion(version: []const u8) bool {
    return std.mem.endsWith(u8, version, "-dev");
}

/// 前缀 v 不参与比对；其余字符必须精确相同才视为同一版本。
pub fn isNewerVersion(current: []const u8, latest: []const u8) bool {
    return !std.mem.eql(u8, stripVPrefix(current), stripVPrefix(latest));
}

fn stripVPrefix(version: []const u8) []const u8 {
    if (version.len > 0 and version[0] == 'v') return version[1..];
    return version;
}

fn fetchReleaseJson(gpa: Allocator, io: Io) !(?[]u8) {
    var client: std.http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();

    var response: std.Io.Writer.Allocating = .init(gpa);
    defer response.deinit();

    const headers = [_]std.http.Header{
        .{ .name = "Accept", .value = "application/vnd.github+json" },
        .{ .name = "User-Agent", .value = "Veonida-Update-Checker" },
        .{ .name = "X-GitHub-Api-Version", .value = "2022-11-28" },
    };

    const result = try client.fetch(.{
        .location = .{ .url = releases_url },
        .extra_headers = &headers,
        .response_writer = &response.writer,
        .keep_alive = false,
    });

    if (result.status == .not_found) return null;
    if (result.status != .ok) return error.GitHubReleaseRequestFailed;
    return try response.toOwnedSlice();
}
