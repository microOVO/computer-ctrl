import { readFile } from 'node:fs/promises';
import { createInterface } from 'node:readline';
import { z } from 'zod';
import { callDesktop, closeDesktop, desktopInfo, tools } from './lib/desktop.js';

async function handle(line) {
  let id = null;
  try {
    const request = JSON.parse(line.replace(/^\uFEFF/, ''));
    id = request.id ?? null;
    const { op, args } = request;
    if (op === 'hello') {
      const schemas = Object.fromEntries(Object.entries(tools).map(([name, tool]) => [name, z.toJSONSchema(tool.schema)]));
      return { id, ok: true, protocol: 'cu/1', ...desktopInfo(), operations: Object.keys(tools), schemas };
    }
    if (typeof op !== 'string') throw new Error('Expected an operation name.');
    if (!Object.hasOwn(tools, op)) return { id, ok: false, protocol: 'cu/1', reason: 'unknown-op', error: 'Unknown operation: ' + op };
    const result = await callDesktop(op, args);
    return { id, ok: true, protocol: 'cu/1', result };
  } catch (error) {
    return { id, ok: false, protocol: 'cu/1', error: error.message };
  }
}

const [mode, value, ...extra] = process.argv.slice(2);
function write(response) { process.stdout.write(JSON.stringify(response) + '\n'); }
if (mode === '--serve' && value === undefined) {
  const lines = createInterface({ input: process.stdin, crlfDelay: Infinity });
  for await (const line of lines) if (line.trim()) write(await handle(line));
} else if ((mode === '--file' || mode === '--request') && value !== undefined && extra.length === 0) {
  try {
    const response = await handle(mode === '--file' ? await readFile(value, 'utf8') : value);
    write(response);
    if (!response.ok) process.exitCode = 1;
  } catch (error) {
    write({ id: null, ok: false, protocol: 'cu/1', error: error.message });
    process.exitCode = 1;
  }
} else {
  console.error('Usage: node computer.js --request <json> | --file <request.json> | --serve');
  process.exitCode = 2;
}
process.once('SIGTERM', () => { closeDesktop(); process.exit(143); });
