import { load } from './wasi.js';

let engine;
const ready = fetch('luft.wasm').then(async (r) => {
  if (!r.ok) throw new Error(`luft.wasm: ${r.status}`);
  engine = await load(await r.arrayBuffer());
  postMessage({ type: 'ready' });
}).catch((e) => postMessage({ type: 'failed', message: String(e.message ?? e) }));

onmessage = async ({ data }) => {
  await ready;
  if (!engine) return;
  const lines = [];
  engine(data.text, (line) => {
    if (line.startsWith('info ')) postMessage({ type: 'info', id: data.id, line });
    else lines.push(line);
  });
  postMessage({ type: 'answer', id: data.id, lines });
};
