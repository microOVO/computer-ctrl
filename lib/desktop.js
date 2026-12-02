import { execFile } from 'node:child_process';
import { mkdir, rm, stat } from 'node:fs/promises';
import { randomUUID } from 'node:crypto';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { z } from 'zod';

const localFile = name => fileURLToPath(new URL(name, import.meta.url));
const windowsScript = localFile('./computer-tools.ps1');
const platform = process.platform;
const wayland = platform === 'linux' &&
  (process.env.XDG_SESSION_TYPE === 'wayland' || Boolean(process.env.WAYLAND_DISPLAY && process.env.XDG_SESSION_TYPE !== 'x11'));
const workers = {
  win32: ['powershell.exe', ['-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', windowsScript]],
  linux: ['python3', [localFile('./linux-desktop.py')]],
  darwin: ['swift', [localFile('./macos-desktop.swift')]],
};
const pending = new Set();

export function closeDesktop() {
  for (const child of pending) child.kill();
}

export function desktopInfo() {
  const session = platform === 'linux' ? (wayland ? 'wayland' : process.env.DISPLAY ? 'x11' : 'headless') : null;
  const supported = Boolean(workers[platform]) && session !== 'headless';
  return {
    os: { win32: 'windows', darwin: 'macos', linux: 'linux' }[platform] ?? platform,
    arch: process.arch,
    session,
    supported,
    capabilities: {
      windows: supported,
      controls: supported,
      screenshot: supported && session !== 'wayland',
      recording: supported && session !== 'wayland',
    },
  };
}

function run(request, signal, timeout = platform === 'darwin' ? 45000 : 15000) {
  const worker = workers[platform];
  if (!worker) throw new Error('Desktop control is unavailable on ' + platform + '.');
  if (!desktopInfo().supported) throw new Error('Connect to an interactive Linux desktop session.');
  let payload = request;
  if (platform === 'linux') payload = { ...request, wayland };
  return new Promise((resolve, reject) => {
    const child = execFile(worker[0], worker[1], {
      windowsHide: true, maxBuffer: 16 * 1024 * 1024, signal, timeout,
    }, (error, stdout, stderr) => {
      pending.delete(child);
      if (error) {
        const message = error.code === 'ENOENT' ? 'Required command was not found: ' + worker[0] : null;
        reject(new Error(stderr.trim() || message || 'The desktop operation failed, timed out or was canceled.'));
      } else {
        resolve(stdout.trim());
      }
    });
    pending.add(child);
    child.stdin.on('error', () => {});
    child.stdin.end(JSON.stringify(payload), 'utf8');
  });
}

const identifier = z.string().min(1).max(1024).describe('Opaque ID from the latest window or control list.');
const coordinate = z.number().int().min(-2147483648).max(2147483647);
const region = z.object({
  x: coordinate, y: coordinate,
  width: z.number().int().min(2).max(32768),
  height: z.number().int().min(2).max(32768),
});

export const tools = {
  list_windows: {
    description: 'List top-level windows in the local desktop session.',
    schema: z.object({}),
    annotations: { readOnlyHint: true },
    async call(_, signal) {
      return JSON.parse(await run({ operation: 'list' }, signal));
    },
  },
  observe_window: {
    description: 'Read a window’s accessible controls and optionally capture a PNG.',
    schema: z.object({ window: identifier, screenshot: z.boolean().default(true) }),
    annotations: { readOnlyHint: true },
    async call(args, signal) {
      return JSON.parse(await run({ operation: 'observe', ...args }, signal));
    },
  },
  click: {
    description: 'Invoke, toggle, or select an accessible control from observe_window.',
    schema: z.object({ window: identifier, element: identifier }),
    async call(args, signal) {
      return JSON.parse(await run({ operation: 'click', ...args }, signal));
    },
  },
  set_text: {
    description: 'Replace the contents of an editable control from observe_window.',
    schema: z.object({ window: identifier, element: identifier, text: z.string().max(16384) }),
    async call(args, signal) {
      return JSON.parse(await run({ operation: 'set_text', ...args }, signal));
    },
  },
  record_screen: {
    description: 'Record the local desktop or a rectangular region and return the MP4 path.',
    schema: z.object({
      seconds: z.number().int().min(1).max(60),
      fps: z.number().int().min(1).max(60).default(15),
      region: region.optional(),
    }),
    annotations: { destructiveHint: false },
    async call({ seconds, fps, region }, signal) {
      if (!desktopInfo().capabilities.recording) throw new Error('Recording is unavailable on this desktop session.');
      const directory = path.resolve(process.env.COMPUTER_CTRL_RECORDINGS || path.join(os.homedir(), 'Videos', 'Computer Ctrl'));
      await mkdir(directory, { recursive: true });
      const stamp = new Date().toISOString().replace(/[:.]/g, '-');
      const output = path.join(directory, 'computer-ctrl-' + stamp + '-' + randomUUID() + '.mp4');
      const bounds = platform === 'win32' && region
        ? [region.x, region.y, region.width, region.height].join(',')
        : region;
      try {
        await run({ operation: 'record', output, region: bounds, seconds, fps }, signal, (seconds + 60) * 1000);
        if ((await stat(output)).size === 0) throw new Error('The recorder produced an empty file.');
      } catch (error) {
        await rm(output, { force: true }).catch(() => {});
        throw error;
      }
      return { path: output };
    },
  },
};

export async function callDesktop(name, args, signal) {
  if (!Object.hasOwn(tools, name)) throw new Error('Unknown operation: ' + name);
  const tool = tools[name];
  return tool.call(tool.schema.parse(args ?? {}), signal);
}
