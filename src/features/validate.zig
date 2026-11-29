const std = @import("std");
const Io = std.Io;
const app = @import("GTA_Validator");
const Manifest = app.Manifest;

pub fn run(init: std.process.Init, cli: *app.Cli) !void {
    try cli.parseValidate();
    if (cli.isValidateHelp()) return cli.validateHelp();

    const io = init.io;
    const gpa = init.gpa;

    const args = try cli.getValidateArgs();

    const manifest_json = try Io.Dir.cwd().readFileAlloc(io, args.manifest, gpa, .unlimited);
    defer gpa.free(manifest_json);

    const parsed = try std.json.parseFromSlice(
        Manifest,
        gpa,
        manifest_json,
        .{ .ignore_unknown_fields = true }, // Prevents errors on unmapped JSON keys
    );

    defer parsed.deinit();

    var report = try app.validator.validate(
        init.gpa,
        init.io,
        parsed.value,
        args.root_path,
        .{ .workers = args.workers },
    );
    defer report.deinit(gpa);

    switch (report.status()) {
        .valid => std.log.info("{s}{s}✓{s} All validations passed", .{ BOLD, GREEN, RESET }),
        .non_fatal => {
            std.log.warn("{s}{s}!{s} Found non-fatal issues:", .{ BOLD, YELLOW, RESET });
            // todo: 输出为表格
            for (report.issues.items) |issue| {
                std.log.warn("  - {s} ({t})", .{ issue.path, issue.kind });
            }
        },
        .invalid => {
            std.log.err("{s}{s}✗{s} Validation failed due to fatal issues:", .{ BOLD, RED, RESET });
            // todo: 输出为表格
            for (report.issues.items) |issue| {
                std.log.err("  - {s} ({t})", .{ issue.path, issue.kind });
            }
        },
    }
}

// todo: 将颜色/粗体封装为函数调用
const BOLD = "\x1b[1m";
const GREEN = "\x1b[32m";
const YELLOW = "\x1b[33m";
const RED = "\x1b[31m";
const RESET = "\x1b[0m";
