const std = @import("std");
const Io = std.Io;
const Cli = @import("../Cli.zig");
const validator = @import("../validator.zig");
const embeded = @import("../embeded.zig");
const Manifest = @import("../Manifest.zig");

pub fn run(init: std.process.Init, cli: *Cli) !void {
    try cli.parseValidate();
    if (cli.isValidateHelp()) return cli.validateHelp();

    const io = init.io;
    const gpa = init.gpa;
    const arena = init.arena.allocator();

    const args = try cli.getValidateArgs();

    var manifest_text: []const u8 = undefined;
    if (args.manifest) |path| {
        manifest_text = try Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited);
    } else if (args.preset) |name| {
        manifest_text = embeded.find(name) orelse return error.PresetNotFound;
    }

    const parsed = std.json.parseFromSlice(
        Manifest,
        gpa,
        manifest_text,
        .{ .ignore_unknown_fields = true }, // Prevents errors on unmapped JSON keys
    ) catch |err| {
        std.log.err("Failed to parse manifest JSON", .{});
        return err;
    };

    defer parsed.deinit();

    var report = try validator.validate(
        init.gpa,
        init.io,
        parsed.value,
        args.root_path,
        .{ .workers = args.workers },
    );
    defer report.deinit(gpa);

    switch (report.status()) {
        .valid => {
            std.log.info("{s}{s}✔{s} All validations passed", .{ BOLD, GREEN, RESET });
            try report.printTable(io, gpa);
        },
        .non_fatal => {
            std.log.warn("{s}{s}!{s} Found issues:", .{ BOLD, YELLOW, RESET });
            try report.printTable(io, gpa);
        },
        .invalid => {
            std.log.err("{s}{s}✘{s} Validation failed:", .{ BOLD, RED, RESET });
            try report.printTable(io, gpa);
        },
    }
}

// todo: 将颜色/粗体封装为函数调用
const BOLD = "\x1b[1m";
const GREEN = "\x1b[32m";
const YELLOW = "\x1b[33m";
const RED = "\x1b[31m";
const RESET = "\x1b[0m";
