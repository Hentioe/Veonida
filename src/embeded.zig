const std = @import("std");

pub const gta6_xbox_v1_0_2_1_cyberleek_manifest_json = @embedFile("embeded/GTA6.Xbox.v1.0.2.1-CYBERLEEK.manifest.json");

pub fn find(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "GTA6.Xbox.v1.0.2.1-CYBERLEEK")) {
        return gta6_xbox_v1_0_2_1_cyberleek_manifest_json;
    }
    return null;
}
