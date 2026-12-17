// The few WASI calls the engine makes: printing, the clock and random numbers (Swift seeds
// its hash tables). Everything else answers "not supported".
export async function load(bytes) {
  let memory;
  let pending = '';
  let sink = () => {};
  const decoder = new TextDecoder();
  const view = () => new DataView(memory.buffer);

  const calls = {
    fd_write(fd, vectors, count, written) {
      let total = 0;
      for (let i = 0; i < count; i++) {
        const at = view().getUint32(vectors + 8 * i, true);
        const size = view().getUint32(vectors + 8 * i + 4, true);
        pending += decoder.decode(new Uint8Array(memory.buffer, at, size), { stream: true });
        total += size;
      }
      view().setUint32(written, total, true);
      const lines = pending.split('\n');
      pending = lines.pop();
      for (const line of lines) sink(line);
      return 0;
    },
    // a terminal, so that the C library prints line by line and not in blocks
    fd_fdstat_get(fd, out) {
      new Uint8Array(memory.buffer, out, 24).fill(0);
      view().setUint8(out, 2);
      view().setBigUint64(out + 8, 1n << 6n, true); // may write, may not seek
      return 0;
    },
    clock_time_get(id, precision, out) {
      view().setBigUint64(out, BigInt(Math.round((performance.timeOrigin + performance.now()) * 1e6)), true);
      return 0;
    },
    clock_res_get(id, out) {
      view().setBigUint64(out, 1000n, true);
      return 0;
    },
    random_get(at, size) {
      crypto.getRandomValues(new Uint8Array(memory.buffer, at, size));
      return 0;
    },
    environ_sizes_get(count, size) {
      view().setUint32(count, 0, true);
      view().setUint32(size, 0, true);
      return 0;
    },
    environ_get: () => 0,
    args_sizes_get(count, size) {
      view().setUint32(count, 0, true);
      view().setUint32(size, 0, true);
      return 0;
    },
    args_get: () => 0,
    proc_exit(code) { throw new Error(`the engine stopped (${code})`); },
  };
  const unsupported = () => 52;
  const wasi = new Proxy(calls, { get: (t, name) => t[name] ?? unsupported });

  const module = await WebAssembly.compile(bytes);
  const imports = {};
  for (const i of WebAssembly.Module.imports(module)) {
    (imports[i.module] ??= {})[i.name] = i.module === 'wasi_snapshot_preview1' ? wasi[i.name] : unsupported;
  }
  const { exports } = await WebAssembly.instantiate(module, imports);
  memory = exports.memory;
  exports._initialize?.();
  const buffer = exports.buffer();

  /** Sends one command; calls onLine for every line of the answer. */
  return function command(text, onLine = () => {}) {
    sink = onLine;
    const bytes = new TextEncoder().encode(text);
    if (bytes.length > 16384) throw new Error('command too long');
    new Uint8Array(memory.buffer, buffer, bytes.length).set(bytes);
    exports.command(bytes.length);
  };
}
