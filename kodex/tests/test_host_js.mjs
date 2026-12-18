// Node test for host.js logic with a mocked YoWASP module (no network, no real compiler).
import assert from 'node:assert/strict';
import { buildTree, toBase64, compile } from '../ATHARVCode/Toolchain/host.js';

assert.deepEqual(buildTree({ 'work/a.c': 'x', 'work/inc/b.h': 'y', 'top.txt': 'z' }),
  { work: { 'a.c': 'x', inc: { 'b.h': 'y' } }, 'top.txt': 'z' });
assert.equal(toBase64(new Uint8Array([0, 97, 115, 109])), Buffer.from([0, 97, 115, 109]).toString('base64'));
const big = new Uint8Array(200000).map((_, i) => i % 251);
assert.equal(toBase64(big), Buffer.from(big).toString('base64'));

let calls = [];
const good = { async runClang(args, files, options) {
  if (!args) return;
  calls.push({ args, files });
  options.stderr(new TextEncoder().encode('warning: demo\n'));
  return { work: { 'out.wasm': new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0]) } };
} };
let r = await compile({ args: ['clang', '-o', 'work/out.wasm', 'work/main.c'], files: { 'work/main.c': 'int main(){}' }, output: 'work/out.wasm' }, async () => good);
assert.equal(r.ok, true); assert.match(r.diagnostics, /warning: demo/);
assert.equal(Buffer.from(r.wasm, 'base64').subarray(0, 4).toString('latin1'), '\0asm');
assert.deepEqual(calls[0].files, { work: { 'main.c': 'int main(){}' } });
console.log('host.js: compile success path OK');

// compile error path: runtime throws an Exit-like error after writing diagnostics
const bad = { async runClang(args, files, options) {
  if (!args) return;
  options.stderr(new TextEncoder().encode('work/main.c:1:5: error: expected ;\n'));
  const e = new Error('exit'); e.code = 1; throw e;
} };
// init is cached from the first loader, so load a fresh module instance to test the error path
const fresh = await import('../ATHARVCode/Toolchain/host.js?fresh=1');
r = await fresh.compile({ args: ['clang'], files: {}, output: 'work/out.wasm' }, async () => bad);
assert.equal(r.ok, false); assert.match(r.diagnostics, /error: expected ;/); assert.equal(r.stage, 'compile');
console.log('host.js: compile error path OK');

// loader failure path
const fresh2 = await import('../ATHARVCode/Toolchain/host.js?fresh=2');
r = await fresh2.compile({ args: ['clang'], files: {}, output: 'x' }, async () => { throw new Error('bundle missing'); });
assert.equal(r.ok, false); assert.equal(r.stage, 'init'); assert.match(r.diagnostics, /bundle missing/);
console.log('host.js: init failure path OK');
