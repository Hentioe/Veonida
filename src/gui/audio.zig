const std = @import("std");
const zaudio = @import("zaudio");
const resources = @import("gui_resources");

var engine: *zaudio.Engine = undefined;
var initialized: bool = false;

// 内部提示音的缓存
var cached: std.AutoHashMap(InternalSound, Played) = undefined;

pub fn init(gpa: std.mem.Allocator) !void {
    std.debug.assert(!initialized);
    zaudio.init(gpa);
    errdefer zaudio.deinit();
    cached = std.AutoHashMap(InternalSound, Played).init(gpa);
    errdefer cached.deinit();

    // 引擎创建后默认也会尝试启动设备，但显式启动可以确保提示音开始播放前
    // 设备已经进入可输出状态，并把启动失败直接暴露为主程序错误。
    engine = try zaudio.Engine.create(null);
    errdefer engine.destroy();
    // try engine.setVolume(1.0);
    try engine.start();

    // 记录设备状态可区分“后端启动失败”和“声音节点未播放”，三项都是播放链路的关键状态。
    if (engine.getDeviceMut()) |device| {
        try device.start();
        std.log.info(
            "Audio device: started={any}, state={t}, sample_rate={d}",
            .{ device.isStarted(), device.getState(), device.getSampleRate() },
        );
    } else {
        std.log.warn("ZAUDIO did not expose a playback device", .{});
    }

    initialized = true;
}

const Played = struct {
    decoder: *zaudio.Decoder,
    sound: *zaudio.Sound,

    fn destroy(self: Played) void {
        self.sound.destroy();
        self.decoder.destroy();
    }
};

/// 内置提示音的稳定键同时用于资源选择和缓存查找。
pub const InternalSound = enum { alert, invalid };

pub fn play(is: InternalSound) !void {
    if (cached.getPtr(is)) |played| {
        // 已播放完毕或正在播放时都回到第 0 秒，保证下一次调用从提示音开头播放。
        try played.sound.seekToSecond(0);
        try played.sound.start();
        return;
    }

    // 首次播放时才创建 decoder 和 sound；成功后保存到哈希表供后续复用。
    const data = switch (is) {
        .alert => resources.alert_ogg,
        .invalid => resources.invalid_ogg,
    };
    const decoder = try zaudio.Decoder.createFromMemory(
        @ptrCast(data.ptr),
        data.len,
        zaudio.Decoder.Config.initDefault(),
    );
    errdefer decoder.destroy();

    const sound = try engine.createSoundFromDataSource(
        decoder.asDataSourceMut(),
        .{ .wait_init = true, .no_spatialization = true },
        null,
    );
    errdefer sound.destroy();

    // sound.setVolume(1.0);
    try sound.start();
    try cached.put(is, .{ .decoder = decoder, .sound = sound });

    std.log.info(
        "Audio sound: playing={any}, length={d:.2}s",
        .{ sound.isPlaying(), try sound.getLengthInSeconds() },
    );
}

pub fn deinit() void {
    std.debug.assert(initialized);
    var iterator = cached.valueIterator();
    while (iterator.next()) |played| played.destroy();
    cached.deinit();
    engine.destroy();
    zaudio.deinit();
    initialized = false;
}
