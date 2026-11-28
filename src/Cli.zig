const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Args = std.process.Args;
const clap = @import("clap");
const Self = @This();

const params = clap.parseParamsComptime(
    \\-h, --help             Display this help and exit.
    \\-o, --output <str>     Write the manifest JSON to a file.
    \\-e, --exclude <str>... Exclude matching files or directories.
    \\<str>...               Command and arguments.
    \\
);
const Res = clap.Result(clap.Help, &params, clap.parsers.default);

io: Io,
gpa: Allocator,
args: Args,
res: Res,

pub fn deinit(self: *Self) void {
    self.res.deinit();
}

pub fn parse(init: std.process.Init) !Self {
    var diag = clap.Diagnostic{};
    const res = clap.parse(clap.Help, &params, clap.parsers.default, init.minimal.args, .{
        .diagnostic = &diag,
        .allocator = init.gpa,
    }) catch |err| {
        try diag.reportToFile(init.io, .stderr(), err);
        return err;
    };

    return .{
        .io = init.io,
        .gpa = init.gpa,
        .args = init.minimal.args,
        .res = res,
    };
}

pub fn isHelp(self: *const Self) bool {
    return self.res.args.help != 0;
}

pub fn positionals(self: *const Self) []const []const u8 {
    return self.res.positionals[0];
}

pub fn output(self: *const Self) ?[]const u8 {
    return self.res.args.output;
}

pub fn excludes(self: *const Self) []const []const u8 {
    return self.res.args.exclude;
}

pub fn help(self: *const Self) !void {
    try clap.helpToFile(self.io, .stderr(), clap.Help, &params, .{});
}
