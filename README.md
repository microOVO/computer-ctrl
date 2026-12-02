# Computer Ctrl

[English](./README.en.md) | **简体中文**

所有AI系统都能使用的computer-use。通过本地 MCP 或 JSON 查看窗口、获取截图、操作可访问控件和录制桌面。程序在目标电脑的当前图形会话中运行。

## 接入 AI

用 Node.js 20 或更新版本，在插件目录运行 `npm ci`，然后将配置添加到支持本地 stdio MCP 的 AI 客户端。将示例中的脚本路径换成本机绝对路径。

```json
{
  "mcpServers": {
    "computer-ctrl": {
      "command": "node",
      "args": ["<插件目录>/mcp.js"]
    }
  }
}
```

AI 可以依次使用 `list_windows`、`observe_window`、`set_text` 或 `click`，再观察窗口来核对结果。控件操作依赖应用提供的系统无障碍接口。可执行本机命令的客户端也能通过 JSON 调用同一组工具。

```powershell
node computer.js --request '{"id":1,"op":"hello"}'
node computer.js --request '{"id":2,"op":"list_windows"}'
```

`hello` 返回系统、会话能力和参数 JSON Schema。也可以用 `--file request.json` 读取 UTF-8 请求文件，或用 `--serve` 从标准输入逐行接收请求并输出 NDJSON。旧版 Windows PowerShell 可用 `--file` 来避免本地程序参数中的双引号被 PowerShell 改写。

## 平台支持

| 平台 | 窗口和控件 | 截屏与录屏 |
|---|---|---|
| Windows | Windows UI Automation | 已实测。录屏需要带 `gdigrab` 和 `libx264` 的 FFmpeg |
| Linux X11 | AT-SPI。用 `wmctrl` 枚举原生窗口 | 已在 Ubuntu 的 X11 测试桌面实测。截图用 ImageMagick，录屏用 `xdpyinfo` 和带 `x11grab` 的 FFmpeg |
| Linux Wayland | AT-SPI 控件操作已在 Ubuntu 实测 | 画面捕获待接入 Wayland 桌面门户 |
| macOS | Accessibility API 实现，待 macOS 实机验证 | 已实现窗口截图和通过 FFmpeg 录制主屏，待 macOS 实机验证 |

Linux 需要交互式图形会话和 Python 3、PyGObject、AT-SPI 的 GI 绑定。Debian/Ubuntu 的 X11 依赖可用 `python3-gi gir1.2-atspi-2.0 at-spi2-core wmctrl imagemagick x11-utils ffmpeg` 安装。macOS 需要 Swift 命令行工具，并允许启动程序使用「辅助功能」和「屏幕录制」。

## 录屏

`record_screen` 单次录制 1 到 60 秒并返回本机 MP4 路径。Windows 和 X11 支持桌面或矩形区域。macOS 使用主屏像素坐标。默认输出目录是用户目录下的 `Videos/Computer Ctrl`，可用 `COMPUTER_CTRL_RECORDINGS` 设置。Windows 也可以从插件目录通过 PowerShell 录制。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\lib\pointer.ps1 -Record -Output .\recording.mp4 -Seconds 10
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\lib\pointer.ps1 -StopRecording
```

省略 `-Seconds` 可持续录制，在另一个终端用 `-StopRecording` 保存并结束。需要带 `gdigrab` 和 `libx264` 的 FFmpeg。命令会查找 PATH 和 `%LOCALAPPDATA%\ComputerCtrl\tools`，也可通过 `-FFmpegPath` 指定。更多参数见 [详情](docs/DETAIL.md)。

## 测试

`npm run test:protocol` 验证 JSON 接口。`npm run test:mcp` 在 Windows 或 Linux 打开测试窗口，验证点击、文本输入，以及会话支持的截图和录屏。Linux 测试窗口需要 GTK 3 的 GI 绑定。

MIT。
