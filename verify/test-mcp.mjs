import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { mkdtemp, readFile, rm, stat } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js';

const root = fileURLToPath(new URL('../', import.meta.url));
const windows = process.platform === 'win32';
const linux = process.platform === 'linux';
const wayland = linux && process.env.XDG_SESSION_TYPE === 'wayland';
assert.ok(windows || linux, 'This fixture runs on Windows or Linux.');
const stage = await mkdtemp(path.join(os.tmpdir(), 'computer-ctrl-mcp-'));
const title = 'Computer Ctrl MCP test ' + process.pid;
const ps = ['-NoProfile', '-ExecutionPolicy', 'Bypass'];
const fixture = [
  "$ErrorActionPreference = 'Stop'",
  "$ProgressPreference = 'SilentlyContinue'",
  'Add-Type -AssemblyName System.Windows.Forms, System.Drawing',
  "Add-Type -Namespace PointerFixture -Name Dpi -MemberDefinition '[DllImport(\"user32.dll\")] public static extern bool SetProcessDPIAware();'",
  '[void][PointerFixture.Dpi]::SetProcessDPIAware()',
  '$form = [Windows.Forms.Form]::new()',
  '$form.Text = $env:POINTER_TWO_TEST_TITLE',
  "$form.StartPosition = 'Manual'",
  '$form.Bounds = [Drawing.Rectangle]::new(40, 40, 560, 360)',
  '$form.BackColor = [Drawing.Color]::FromArgb(28,45,77)',
  '$form.TopMost = $true',
  '$field = [Windows.Forms.TextBox]::new()',
  "$field.Name = 'Input'",
  '$field.SetBounds(28, 40, 450, 24)',
  '$button = [Windows.Forms.Button]::new()',
  "$button.Text = 'Apply test value'",
  '$button.SetBounds(28, 88, 220, 36)',
  '$status = [Windows.Forms.Label]::new()',
  "$status.Text = 'Waiting'",
  '$status.SetBounds(28, 150, 450, 28)',
  '$status.ForeColor = [Drawing.Color]::White',
  "$button.Add_Click({ $status.Text = 'Applied: ' + $field.Text })",
  '$form.Controls.AddRange(@($field, $button, $status))',
  '[Windows.Forms.Application]::Run($form)',
].join('\n');

const fixtureCommand = windows ? 'powershell.exe' : 'python3';
const fixtureArgs = windows
  ? [...ps, '-EncodedCommand', Buffer.from(fixture, 'utf16le').toString('base64')]
  : [path.join(root, 'verify', 'test-window-linux.py')];
const windowProcess = spawn(fixtureCommand, fixtureArgs, {
  windowsHide: false,
  stdio: ['ignore', 'ignore', 'inherit'],
  env: { ...process.env, POINTER_TWO_TEST_TITLE: title },
});
const client = new Client({ name: 'computer-ctrl-test', version: '1.0.0' });
const transport = new StdioClientTransport({
  command: process.execPath,
  args: [path.join(root, 'mcp.js')],
  env: { ...process.env, COMPUTER_CTRL_RECORDINGS: stage },
});

async function call(name, args = {}) {
  const response = await client.callTool({ name, arguments: args });
  assert.equal(Boolean(response.isError), false, name + ': ' + response.content[0]?.text);
  return response.content;
}

try {
  await client.connect(transport);
  const { tools } = await client.listTools();
  assert.deepEqual(tools.map(tool => tool.name).sort(), [
    'click', 'list_windows', 'observe_window', 'record_screen', 'set_text',
  ]);
  let window;
  for (let attempt = 0; attempt < 20 && !window; attempt++) {
    const [listing] = await call('list_windows');
    const matches = JSON.parse(listing.text).windows.filter(candidate => candidate.Title === title);
    window = windows ? matches[0] : matches.find(candidate => candidate.Id.startsWith('atspi:'));
    if (!window) await new Promise(resolve => setTimeout(resolve, 200));
  }
  assert.ok(window, 'the synthetic Windows application was not visible');
  const [observed, screenshot] = await call('observe_window', { window: window.Id });
  const { elements, screenshotError } = JSON.parse(observed.text);
  if (wayland) {
    assert.equal(screenshot, undefined);
    assert.match(screenshotError, /X11/);
  } else {
    assert.equal(screenshot?.mimeType, 'image/png');
    assert.equal(Buffer.from(screenshot.data, 'base64').subarray(0, 8).toString('hex'), '89504e470d0a1a0a');
  }
  const button = elements.find(element => element.Name === 'Apply test value');
  const field = elements.find(element => element.Actions.includes('set_text'));
  assert.ok(button?.Actions.includes('click') && field?.Actions.includes('set_text'));
  const value = '测试输入 "MCP"';
  await call('set_text', { window: window.Id, element: field.Id, text: value });
  await call('click', { window: window.Id, element: button.Id });
  const [updated] = await call('observe_window', { window: window.Id, screenshot: false });
  assert.ok(JSON.parse(updated.text).elements.some(element => element.Name === 'Applied: ' + value));
  const stale = await client.callTool({ name: 'click', arguments: { window: window.Id, element: '0.0' } });
  assert.equal(stale.isError, true);
  console.log('MCP discovered five tools, changed text, clicked and verified the new state.');

  if (wayland) {
    const unavailable = await client.callTool({ name: 'record_screen', arguments: { seconds: 1 } });
    assert.equal(unavailable.isError, true);
    assert.match(unavailable.content[0].text, /unavailable/);
    console.log('Wayland screenshot and recording returned explicit capability errors.');
  } else {
    const [recorded] = await call('record_screen', { seconds: 2, fps: 15, region: { x: 64, y: 84, width: 464, height: 256 } });
    const video = JSON.parse(recorded.text).path;
    assert.equal(path.dirname(video), stage);
    assert.ok((await stat(video)).size > 1000);
    const bytes = await readFile(video);
    assert.equal(bytes.subarray(4, 8).toString(), 'ftyp');
    assert.ok(bytes.includes(Buffer.from('moov')));
    const ffmpeg = windows ? path.join(process.env.LOCALAPPDATA, 'ComputerCtrl', 'tools', 'ffmpeg.exe') : 'ffmpeg';
    const decodeArgs = ['-v', 'error', '-xerror', '-i', video, '-f', 'null', '-'];
    let decoder = ffmpeg;
    try { execFileSync(decoder, decodeArgs, { windowsHide: true }); }
    catch (error) {
      if (error.code !== 'ENOENT') throw error;
      decoder = windows ? 'ffmpeg.exe' : 'ffmpeg';
      execFileSync(decoder, decodeArgs, { windowsHide: true });
    }
    if (windows) {
      const pixel = execFileSync(decoder, [
        '-v', 'error', '-ss', '1', '-i', video,
        '-vf', 'format=rgb24,crop=1:1:400:190', '-frames:v', '1', '-f', 'rawvideo', '-',
      ], { windowsHide: true });
      const expectedBackground = [28, 45, 77];
      assert.ok(pixel.length === 3 && pixel.every((channel, index) => Math.abs(channel - expectedBackground[index]) < 15),
        'the recording did not capture the test window background');
    }
    console.log('MCP captured PNG and saved and decoded a two-second MP4 of the test desktop.');
  }
} finally {
  await client.close();
  if (windowProcess.exitCode === null && windowProcess.signalCode === null) {
    const closed = new Promise(resolve => windowProcess.once('exit', resolve));
    windowProcess.kill();
    await closed;
  }
  await rm(stage, { recursive: true, force: true });
}

