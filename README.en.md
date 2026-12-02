# Computer Ctrl

computer-use toolkit for any AI system.Inspect desktop windows, take screenshots, operate accessible controls, and record the screen through local MCP or JSON.

## Connect an AI client

Run `npm ci` with Node.js 20 or later in the plugin directory and add the configuration to a client that supports local stdio MCP. Replace the script path with its local absolute path. Start the service from the target machine's graphical session.

```json
{
  "mcpServers": {
    "computer-ctrl": {
      "command": "node",
      "args": ["<plugin directory>/mcp.js"]
    }
  }
}
```

Use `list_windows`, `observe_window`, `set_text`, and `click` to inspect windows, edit text, invoke controls, and check the result. Control actions use the application's accessibility support.

Clients that can run commands can use `node computer.js --request '{"id":1,"op":"hello"}'` to discover platform capabilities and JSON Schemas. Use `--file request.json` for a UTF-8 request file or `--serve` for newline-delimited JSON on stdin and stdout.

## Platforms

| Platform | Windows and controls | Screen capture |
|---|---|---|
| Windows | UI Automation, tested | PNG and MP4 tested. Recording uses FFmpeg with `gdigrab` and `libx264` |
| Linux X11 | AT-SPI, tested on the Ubuntu X11 test display | PNG and MP4 tested. Requires ImageMagick, `xdpyinfo`, and FFmpeg with `x11grab` |
| Linux Wayland | AT-SPI, tested on Ubuntu | Screenshot and recording backend pending |
| macOS | Accessibility implementation, native testing pending | Window screenshots and primary display recording through FFmpeg, native testing pending |

Linux uses Python 3 with PyGObject and the AT-SPI GI bindings. X11 window enumeration requires `wmctrl`. For Debian/Ubuntu X11 install `python3-gi gir1.2-atspi-2.0 at-spi2-core wmctrl imagemagick x11-utils ffmpeg`. macOS needs the Swift command line tools and Accessibility and Screen Recording permissions for the launching application.

## Record the screen

The `record_screen` tool records 1 to 60 seconds and returns the local MP4 path. The default folder is `Videos/Computer Ctrl` under your user directory. Set `COMPUTER_CTRL_RECORDINGS` to choose a different folder. Windows also provides a standalone PowerShell recorder.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\lib\pointer.ps1 -Record -Output .\recording.mp4 -Seconds 10
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\lib\pointer.ps1 -StopRecording
```

Omit `-Seconds` to keep recording. Run `-StopRecording` in another terminal to save and finish. The recorder requires FFmpeg with `gdigrab` and `libx264`. It checks PATH and `%LOCALAPPDATA%\ComputerCtrl\tools`. Use `-FFmpegPath` to supply a specific executable. See [Details](docs/DETAIL.md) for options.

## Test

Run `npm run test:protocol` for the JSON interface tests. Run `npm run test:mcp` on Windows or Linux to check control actions and the capture features available in the current session. The Linux fixture uses GTK 3 GI bindings.

MIT.
