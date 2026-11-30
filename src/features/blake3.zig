const std = @import("std");
const Blake3 = std.crypto.hash.Blake3;
const validator = @import("GTA_Validator");

pub fn run(init: std.process.Init, cli: *validator.Cli) !void {
    try cli.parseBlake3();
    if (cli.isBlake3Help()) return cli.blake3Help();

    const args = try cli.getBlake3Args();
    const digest = try hashFile(init.io, args.file_path);

    // 清单、扫描和验证统一使用 blake3-256 前缀与小写十六进制表示摘要。
    const encoded = std.fmt.bytesToHex(digest, .lower);
    var stdout = std.Io.File.stdout();
    var buffer: [4096]u8 = undefined;
    var stdout_writer = stdout.writer(init.io, &buffer);
    try stdout_writer.interface.writeAll("blake3-256:");
    try stdout_writer.interface.writeAll(&encoded);
    try stdout_writer.interface.writeAll(" ");
    try stdout_writer.interface.writeAll(args.file_path);
    try stdout_writer.interface.writeAll("\n");
    try stdout_writer.interface.flush();
}

/// 根据用户传入的路径打开普通文件，并通过固定大小分块流式计算 BLAKE3 摘要。
fn hashFile(io: std.Io, file_path: []const u8) ![32]u8 {
    var file = try std.Io.Dir.cwd().openFile(io, file_path, .{
        .mode = .read_only,
        .follow_symlinks = false,
    });
    defer file.close(io);

    // 固定 64 KiB 缓冲区避免为大文件一次性分配全部内容。
    var hasher = Blake3.init(.{});
    var buffer: [64 * 1024]u8 = undefined;
    var offset: u64 = 0;

    while (true) {
        const read_count = try file.readPositional(io, &.{buffer[0..]}, offset);
        // 零字节表示到达文件末尾，此时可以结束输入并生成摘要。
        if (read_count == 0) break;

        // 每次只把本轮实际读取到的字节喂给哈希器，不包含缓冲区旧尾部。
        hasher.update(buffer[0..read_count]);
        offset += read_count;
    }

    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    return digest;
}
