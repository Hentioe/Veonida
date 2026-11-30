# Windows 下 `zig build/fetch` 依赖获取失败

## 现象

在 Windows 上执行：

```text
zig build
zig build --fetch
```

使用 `build.zig.zon` 中的 `git+https://github.com/...` 依赖时，出现：

```text
error: unable to discover remote git server capabilities: Unexpected
```

本项目的 GitHub 依赖会同时触发该错误。

## 已确认的排除项

- 依赖仓库地址和 commit 正确。
- `git ls-remote https://github.com/...` 正常。
- Windows 下 Git 使用 libcurl/Schannel 可以访问 GitHub。
- curl 能取得合法的 Git smart HTTP protocol v2 响应。
- Git 强制使用 HTTP/1.1 仍然成功。
- HTTP/2/HTTP/3 协商不是解决办法；当前 Zig 包管理器也不会改用系统 Git 或 HTTP/3。
- Linux 上同一项目和依赖可以正常构建。

因此，这不是项目源码、GitHub 仓库、DNS 或普通 Git 配置问题。

## 根因定位

Zig 包管理器不会调用系统 Git，而是使用 Zig 自己的 HTTP/Git 客户端。

Windows 版本的 Zig `std.Io.Threaded` 网络后端包含原生 AFD socket 路径。对该路径进行诊断后，实际错误为：

```text
error.Unexpected NTSTATUS=0x8000001c (MEDIA_CHANGED)
std.Io.Threaded.openSocketAfd
std.Io.Threaded.netConnectIpWindows
```

最终这个底层 Windows socket 错误被包装成了 `Unexpected`，所以表面上看起来像是 Git server capability 解析失败。

相关的 Windows 网络实现改动是：

```text
9ac1386c10 std.Io.Threaded: windows networking without ws2_32
```

Linux 不经过 Windows AFD 路径，因此同样的依赖在 Linux 上正常并不矛盾。

## 推荐解决方案

### 1. 使用 WSL/Linux 构建

这是当前最简单、最稳定的绕过方式：

```bash
zig build
```

### 2. 在 Linux 预取依赖

在 Linux/WSL 中使用与 Windows 相同版本的 Zig：

```bash
zig build --fetch
```

也可以在 Linux 中直接完成构建。

如果要复用缓存，必须保证 Zig 版本和 `build.zig.zon` 中的依赖 hash 完全一致。仅复制普通 Git clone 或 GitHub archive 不一定能匹配 Zig 包缓存的 hash。

### 3. 使用包含 Winsock 实现的 Zig 构建

使用 Windows 网络仍基于 `ws2_32` Winsock 的 Zig 二进制，或等待上游修复 AFD 后端。不要只根据版本号判断是否修复，应确认实际构建包含对应的 Windows 网络修复。

### 4. 使用 CI/Linux runner

可以在 GitHub Actions 的 Ubuntu runner 上执行构建，再将产物下载到 Windows。

## 不建议尝试的方向

以下设置不能绕过 Zig 自己的 Windows 网络实现：

- `git config protocol.version 1`
- 强制 HTTP/1.1
- 尝试 HTTP/2 或 HTTP/3/QUIC
- 仅验证系统 Git 是否能访问 GitHub

如果必须在 Windows 原生构建，也可以把依赖改成 archive URL 并重新计算 hash，但这会修改 `build.zig.zon`，不再是当前 Git 依赖配置的等价替代。
