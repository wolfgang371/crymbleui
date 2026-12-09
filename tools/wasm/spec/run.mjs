// Runs a wasm32-wasi program under Node's WASI. usage: node run.mjs command PROGRAM.wasm | node run.mjs soak SOAK.wasm
import { readFileSync, mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { WASI } from 'node:wasi';

const [mode, file] = process.argv.slice(2);
const tmp = mkdtempSync(join(tmpdir(), 'crymble-wasm-spec-'));
const wasi = new WASI({ version: 'preview1', args: [file], env: { TMPDIR: '/tmp' }, preopens: { '/tmp': tmp } });
const module = await WebAssembly.compile(readFileSync(file));
// Each WASI function goes in through a plain JS function, a workaround for a node bug (nodejs/node#46777, V8
// crbug.com/13753; present from node 19.4 through 22.22.1 at least, the issue closed as stale, unfixed): called
// straight from wasm, node's WASI functions are V8 fast API calls, and a garbage collection that starts inside one
// (fd_write's malloc reports external memory) walks the stack, reads the wasm caller as a TurboFan frame and crashes
// node with SIGSEGV. Through a JS function the calls took the regular callback path, where a collection is safe
// (measured under gdb on node 22.22.1: no fast call left). Remove it when a node fixes the bug; after a node update,
// check it still holds: `rbreak ^node::wasi::WASI::WasiFunction<.*>::FastCallback` must count no hit in a run.
const wasiImport = Object.fromEntries(Object.entries(wasi.wasiImport).map(([name, f]) => [name, (...args) => f(...args)]));
// Any other import (the web flavour's "crymble" module) is a stub: a spec that reaches the page fails loudly.
const imports = { wasi_snapshot_preview1: wasiImport };
for (const i of WebAssembly.Module.imports(module)) {
  if (i.module !== 'wasi_snapshot_preview1') (imports[i.module] ??= {})[i.name] = () => { throw new Error(`no page in a spec: ${i.module}.${i.name}`); };
}
const instance = await WebAssembly.instantiate(module, imports);

if (mode === 'command') {
  process.exitCode = wasi.start(instance);
} else {
  wasi.initialize(instance);
  const x = instance.exports;
  x.soak_init();
  const heap = [];
  let bad = 0;
  let tickMs = 0; // the app's own work only - the collections between ticks are Boehm's, the same at every level
  for (let t = 0; t < 2000; t++) {
    const t0 = performance.now();
    x.soak_tick(t);
    tickMs += performance.now() - t0;
    x.soak_gc();
    if ((t + 1) % 200 === 0) {
      heap.push(x.soak_heap_kb());
      bad = bad || x.soak_check(t);
    }
  }
  const finalized = x.soak_finalized();
  const growth = Math.max(...heap.slice(1)) - Math.min(...heap.slice(1));
  console.log(`soak: heap KB per 200 ticks ${heap.join(' ')}; finalizers run ${finalized}; rows check ${bad || 'ok'}`);
  console.log(`soak: 2000 ticks in ${tickMs.toFixed(1)} ms`);
  const ok = bad === 0 && finalized > 0 && growth <= 2048;
  console.log(ok ? 'soak: PASS' : 'soak: FAIL');
  process.exitCode = ok ? 0 : 1;
}
