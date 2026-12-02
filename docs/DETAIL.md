# Computer Ctrl

本地 stdio MCP 和 JSON 命令入口提供窗口列表、窗口截图、控件观察、控件操作和录屏。JSON 请求格式为 `{"id":2,"op":"list_windows","args":{}}`。`hello` 会返回当前会话能力和参数定义。

## 窗口操作

用 `list_windows` 获取窗口 ID，再把它作为 `observe_window` 的 `window` 参数获取截图和可访问控件。用返回的控件 ID 调用 `click` 或 `set_text`，然后再次观察核对结果。Windows 使用 UI Automation，Linux 使用 AT-SPI，macOS 使用 Accessibility。JSON 截图在 `result.screenshot` 返回 Base64 PNG，MCP 返回图像内容。

## 录屏

MCP 的 `record_screen` 返回本机 MP4 路径。可在客户端的 MCP 服务配置中设置环境变量 `COMPUTER_CTRL_RECORDINGS` 指定保存目录。

PowerShell 的 `-Record -Output <文件.mp4>` 默认以 30 帧每秒录制整个虚拟桌面，输出 H.264 纯视频。可用 `-Seconds` 限制时长，用 `-StopRecording` 提前保存，用 `-Region '左,上,宽,高'` 限定屏幕像素区域，或用 `-Fps` 调整帧率。输出目录须存在，已有同名文件会保留。

## 自检

`lib/safety-check.ps1 -Json` 检查系统、交互式会话、屏幕、包清单和输入 API 名称。发布前可运行 `verify/verify-publish.ps1 -Json`，获取命中的文件、行号和规则。
