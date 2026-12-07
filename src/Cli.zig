const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const clap = @import("clap");
const scan = @import("cli/scan.zig");
const validate = @import("cli/validate.zig");
const blake3 = @import("cli/blake3.zig");
const version = @import("root.zig").version;

const Self = @This();

pub const SubCommands = enum {
    scan,
    validate,
    blake3,
};

const scan_params = clap.parseParamsComptime(
    \\<str>                     Root path to scan.
    \\-n, --name <str>          Name of the scan.
    \\-p, --platform <str>      Platform of the scan.
    \\-v, --version <str>       Version of the scan.
    \\-s, --source <str>        Source of the scan.
    \\-e, --exclude <str>...    Exclude matching files or directories.
    \\-o, --output <str>        Path to write the scan output.
    \\--workers <usize>         Number of scan workers.
    \\-h, --help                Display this help and exit.
    \\
);

const validate_params = clap.parseParamsComptime(
    \\<str>                     Root path to validate.
    \\-p, --preset <str>        Preset for the validation (e.g., `GTA6.Xbox.v1.0.2.1-CYBERLEEK`).
    \\-m, --manifest <str>      Specify the path to the manifest JSON file.
    \\--workers <usize>         Number of scan workers.
    \\-h, --help                Display this help and exit.
    \\
);

const blake3_params = clap.parseParamsComptime(
    \\<str>                     File path to compute the Blake3 hash for.
    \\-h, --help                Display this help and exit.
    \\
);

const main_params = clap.parseParamsComptime(
    \\-h, --help                Display this help and exit.
    \\<command>                 Subcommand to execute (scan, validate, blake3).
    \\
);

const main_parsers = .{
    .command = clap.parsers.enumeration(SubCommands),
};

const MainRes = clap.ResultEx(clap.Help, &main_params, &main_parsers);
const ScanRes = clap.ResultEx(clap.Help, &scan_params, clap.parsers.default);
const ValidateRes = clap.ResultEx(clap.Help, &validate_params, clap.parsers.default);
const Blake3Res = clap.ResultEx(clap.Help, &blake3_params, clap.parsers.default);

pub const ScanArgs = struct {
    root_path: []const u8,
    name: []const u8,
    platform: []const u8,
    version: []const u8,
    source: []const u8,
    excludes: []const []const u8,
    output: ?[]const u8,
    workers: usize,
};

pub const ValidateArgs = struct {
    root_path: []const u8,
    preset: ?[]const u8,
    manifest: ?[]const u8,
    workers: usize,
};

pub const Blake3Args = struct {
    file_path: []const u8,
};

io: Io,
allocator: Allocator,
args_iter: std.process.Args.Iterator,
main_res: MainRes,
scan_res: ?ScanRes = null,
validate_res: ?ValidateRes = null,
blake3_res: ?Blake3Res = null,

pub fn deinit(self: *Self) void {
    if (self.scan_res) |*r| r.deinit();
    if (self.validate_res) |*r| r.deinit();
    if (self.blake3_res) |*r| r.deinit();
    self.main_res.deinit();
    self.args_iter.deinit();
    self.* = undefined;
}

pub const Feature = enum { scan, validate, blake3 };

pub fn run(self: *Self, app_init: std.process.Init, feature: Feature) !void {
    switch (feature) {
        .scan => try scan.run(app_init, self),
        .validate => try validate.run(app_init, self),
        .blake3 => try blake3.run(app_init, self),
    }
}

pub fn parse(init: std.process.Init) !Self {
    var iter = try init.minimal.args.iterateAllocator(init.gpa);

    _ = iter.next();

    var diag: clap.Diagnostic = .{};
    const res = clap.parseEx(clap.Help, &main_params, &main_parsers, &iter, .{
        .diagnostic = &diag,
        .allocator = init.gpa,
        .terminating_positional = 0,
    }) catch |err| {
        try diag.reportToFile(init.io, .stderr(), err);
        return err;
    };

    return .{
        .io = init.io,
        .allocator = init.gpa,
        .args_iter = iter,
        .main_res = res,
    };
}

pub fn parseScan(self: *Self) !void {
    var diag: clap.Diagnostic = .{};
    const res = clap.parseEx(clap.Help, &scan_params, clap.parsers.default, &self.args_iter, .{
        .diagnostic = &diag,
        .allocator = self.allocator,
    }) catch |err| {
        try diag.reportToFile(self.io, .stderr(), err);
        return err; // propagate error
    };

    self.scan_res = res;
}

pub fn parseValidate(self: *Self) !void {
    var diag: clap.Diagnostic = .{};
    const res = clap.parseEx(clap.Help, &validate_params, clap.parsers.default, &self.args_iter, .{
        .diagnostic = &diag,
        .allocator = self.allocator,
    }) catch |err| {
        try diag.reportToFile(self.io, .stderr(), err);
        return err; // propagate error
    };

    self.validate_res = res;
}

pub fn parseBlake3(self: *Self) !void {
    var diag: clap.Diagnostic = .{};
    const res = clap.parseEx(clap.Help, &blake3_params, clap.parsers.default, &self.args_iter, .{
        .diagnostic = &diag,
        .allocator = self.allocator,
    }) catch |err| {
        try diag.reportToFile(self.io, .stderr(), err);
        return err; // propagate error
    };

    self.blake3_res = res;
}

pub fn subcommand(self: *const Self) ?SubCommands {
    return self.main_res.positionals[0];
}

pub fn isHelp(self: *const Self) bool {
    return self.main_res.args.help != 0;
}

pub fn isScanHelp(self: *const Self) bool {
    if (self.scan_res) |r| {
        return r.args.help != 0;
    }
    return false;
}

pub fn isValidateHelp(self: *const Self) bool {
    if (self.validate_res) |r| {
        return r.args.help != 0;
    }
    return false;
}

pub fn isBlake3Help(self: *const Self) bool {
    if (self.blake3_res) |r| {
        return r.args.help != 0;
    }
    return false;
}

pub fn help(self: *const Self) !void {
    var buf: [1024]u8 = undefined;
    var writer = std.Io.File.stderr().writer(self.io, &buf);
    const w = &writer.interface;
    try w.print("veonida-cli {s}\nUsage: veonida-cli <command> [options]\n\n", .{version});
    try clap.help(w, clap.Help, &main_params, .{});
    try w.flush();
}

pub fn scanHelp(self: *const Self) !void {
    try clap.helpToFile(self.io, .stderr(), clap.Help, &scan_params, .{});
}

pub fn validateHelp(self: *const Self) !void {
    try clap.helpToFile(self.io, .stderr(), clap.Help, &validate_params, .{});
}

pub fn blake3Help(self: *const Self) !void {
    try clap.helpToFile(self.io, .stderr(), clap.Help, &blake3_params, .{});
}

pub fn getScanArgs(self: *const Self) !ScanArgs {
    std.debug.assert(self.scan_res != null);
    const res = self.scan_res.?;

    return .{
        .root_path = res.positionals[0] orelse {
            std.log.err("Missing root path for scan", .{});
            return error.BadScanArgs;
        },
        .name = res.args.name orelse {
            std.log.err("Missing name for scan", .{});
            return error.BadScanArgs;
        },
        .platform = res.args.platform orelse {
            std.log.err("Missing platform for scan", .{});
            return error.BadScanArgs;
        },
        .version = res.args.version orelse {
            std.log.err("Missing version for scan", .{});
            return error.BadScanArgs;
        },
        .source = res.args.source orelse {
            std.log.err("Missing source for scan", .{});
            return error.BadScanArgs;
        },
        .output = res.args.output,
        .excludes = res.args.exclude,
        .workers = res.args.workers orelse 1,
    };
}

pub fn getValidateArgs(self: *const Self) !ValidateArgs {
    std.debug.assert(self.validate_res != null);
    const res = self.validate_res.?;

    // 检查 preset 和 manifest，二者必须至少提供一个
    if (res.args.preset == null and res.args.manifest == null) {
        std.log.err("Missing preset or manifest for scan", .{});
        return error.BadScanArgs;
    }

    return .{
        .root_path = res.positionals[0] orelse {
            std.log.err("Missing root path for validate", .{});
            return error.BadValidateArgs;
        },
        .preset = res.args.preset,
        .manifest = res.args.manifest,
        .workers = res.args.workers orelse 1,
    };
}

pub fn getBlake3Args(self: *const Self) !Blake3Args {
    std.debug.assert(self.blake3_res != null);
    const res = self.blake3_res.?;

    return .{
        .file_path = res.positionals[0] orelse {
            std.log.err("Missing file path for blake3", .{});
            return error.BadBlake3Args;
        },
    };
}
