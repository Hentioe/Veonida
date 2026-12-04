// GUI 资源模块集中管理需要在编译期嵌入的二进制文件。
// 匿名导入只注册在这个模块中，因此共享的 veonida 模块和 CLI 不会接触 ICO 资源。
// @embedFile 使用模块名读取文件字节，而不是把该资源作为普通 Zig 模块导入。
pub const app_icon = @embedFile("app_ico");
