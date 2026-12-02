import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const cli = fileURLToPath(new URL('../computer.js', import.meta.url));
const calls = [
  { id: 1, op: 'hello' },
  { id: 2, op: 'list_windows' },
  { id: 3, op: 'record_screen', args: { seconds: 61 } },
  { id: 4, op: 'pointer.start' },
];
const result = spawnSync(process.execPath, [cli, '--serve'], {
  input: calls.map(value => JSON.stringify(value)).join('\n') + '\n{broken\n',
  encoding: 'utf8',
  timeout: 70000,
});
assert.equal(result.status, 0, result.stderr);
const [hello, windows, range, retired, malformed] = result.stdout.trim().split('\n').map(line => JSON.parse(line));
assert.ok(hello.ok && hello.protocol === 'cu/1');
assert.equal(hello.id, 1);
assert.equal(hello.schemas.record_screen.properties.seconds.maximum, 60);
assert.equal(windows.id, 2);
if (hello.supported) {
  assert.ok(windows.ok, windows.error);
  assert.ok(Array.isArray(windows.result.windows));
} else {
  assert.equal(windows.ok, false);
}
assert.equal(range.ok, false);
assert.equal(retired.reason, 'unknown-op');
assert.equal(malformed.ok, false);
assert.equal(malformed.id, null);

const oneshot = spawnSync(process.execPath, [cli, '--request', '{"id":"single","op":"hello"}'], {
  encoding: 'utf8',
  timeout: 10000,
});
assert.equal(oneshot.status, 0, oneshot.stderr);
assert.equal(JSON.parse(oneshot.stdout).id, 'single');
console.log('JSON one-shot, NDJSON, capability schemas, validation, and retired pointer operations passed.');
