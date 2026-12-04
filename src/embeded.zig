const std = @import("std");
const builtin = @import("builtin");

pub const test_linux_0_0_1_dev_manifest_json = @embedFile("embeded/test.linux.0.0.1-dev.manifest.json");
pub const gta6_xbox_v1_0_2_1_cyberleek_manifest_json = @embedFile("embeded/GTA6.Xbox.v1.0.2.1-CYBERLEEK.manifest.json");
pub const gta6_xbox_v1_0_2_1_fitgirl_manifest_json = @embedFile("embeded/GTA6.Xbox.v1.0.2.1-FitGirl.manifest.json");

pub const NAME_TEST_LINUX_0_0_1_DEV = "test.linux.0.0.1-dev";
pub const NAME_GTA6_XBOX_V1_0_2_1_CYBERLEEK = "GTA6.Xbox.v1.0.2.1-CYBERLEEK";
pub const NAME_GTA6_XBOX_V1_0_2_1_FITGIRL = "GTA6.Xbox.v1.0.2.1-FitGirl";

pub fn find(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, NAME_GTA6_XBOX_V1_0_2_1_CYBERLEEK)) {
        return gta6_xbox_v1_0_2_1_cyberleek_manifest_json;
    }
    if (std.mem.eql(u8, name, NAME_GTA6_XBOX_V1_0_2_1_FITGIRL)) {
        return gta6_xbox_v1_0_2_1_fitgirl_manifest_json;
    }
    if (builtin.mode == .debug and std.mem.eql(u8, name, NAME_TEST_LINUX_0_0_1_DEV)) {
        return test_linux_0_0_1_dev_manifest_json;
    }
    return null;
}
