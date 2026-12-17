// Runs the WebAssembly build in Node: node site/engine.test.mjs
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { load } from './wasi.js';

const engine = await load(await readFile(new URL('./luft.wasm', import.meta.url)));
const ask = (text) => { const out = []; engine(text, (l) => out.push(l)); return out; };
const start = 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1';

let out = ask(`state ${start};e2e4 e7e5`);
assert.equal(out[0], 'state playing');
assert.equal(out[2].split(' ').length - 1, 29);
assert.equal(ask(`state ${start};f2f3 e7e5 g2g4 d8h4`)[0], 'state mate');
assert.equal(ask(`state ${start};g1f3 g8f6 f3g1 f6g8 g1f3 g8f6 f3g1 f6g8`)[0], 'state repetition');
assert.deepEqual(ask('state nonsense;'), ['error']);
assert.deepEqual(ask(`state ${start};e2e5`), ['error']);

out = ask('go 2000 0 r5rk/5p1p/5R2/4B3/8/8/7P/7K w - - 0 1;');
assert.match(out.at(-2), / mate 3 /);
ask('new');
const before = performance.now();
out = ask(`go 1000 0 ${start};`);
assert.ok(performance.now() - before < 1300);
assert.match(out.at(-1), /^bestmove [a-h][1-8][a-h][1-8]$/);
const [, depth, nodes, ms] = out.at(-2).split(' ');
console.log(`ok: depth ${depth}, ${nodes} nodes, ${Math.round(nodes / ms)}k nodes/s`);
assert.ok(Number(depth) >= 8);
