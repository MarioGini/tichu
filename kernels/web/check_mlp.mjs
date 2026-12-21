// Checks web kernels (kernels/build_web.sh) against a plain JavaScript
// forward pass of a random net shaped like the play net, and times them:
//   node kernels/web/check_mlp.mjs web/mlp_kernel_relaxed.wasm web/mlp_kernel.wasm
// Exits non-zero when a kernel's output is off (beyond float32 rounding).
import fs from 'fs';

const sizes = [431, 256, 128, 64, 1];
const layers = sizes.length - 1;
const prefix = 373;
let seed = 1;
const rnd = () => (seed = (seed * 1103515245 + 12345) % 2147483648) / 2147483648 - 0.5;
const W = [];
const B = [];
for (let l = 0; l < layers; l++) {
  W.push(Array.from({ length: sizes[l + 1] * sizes[l] }, () => rnd() * 0.2));
  B.push(Array.from({ length: sizes[l + 1] }, () => rnd() * 0.1));
}
// One prefix and, as a turn has many legal plays, several suffixes. Seven:
// a batch of four, then three scored one by one.
const count = 7;
const inputs = (n) => Array.from({ length: n }, () => (rnd() < -0.25 ? rnd() + 0.5 : 0));
const shared = inputs(prefix);
const suffixes = Array.from({ length: count }, () => inputs(sizes[0] - prefix));

function forward(x) {
  let a = x;
  for (let l = 0; l < layers; l++) {
    const out = [];
    for (let j = 0; j < sizes[l + 1]; j++) {
      let s = B[l][j];
      for (let i = 0; i < sizes[l]; i++) s += W[l][j * sizes[l] + i] * a[i];
      out.push(l < layers - 1 ? Math.max(0, s) : s);
    }
    a = out;
  }
  return a[0];
}
const reference = suffixes.map((s) => forward([...shared, ...s]));

let failed = false;
for (const file of process.argv.slice(2)) {
  if (!WebAssembly.validate(fs.readFileSync(file))) {
    console.log(`${file}: not supported by this runtime, skipped`);
    continue;
  }
  const { instance } = await WebAssembly.instantiate(fs.readFileSync(file), {});
  const e = instance.exports;
  // Allocates and fills; a call may grow the memory, so views are fresh.
  const put = (Type, values) => {
    const at = e.tk_alloc(values.length * Type.BYTES_PER_ELEMENT);
    new Type(e.memory.buffer, at, values.length).set(values);
    return at;
  };
  const net = e.tk_net_new(layers, put(Int32Array, sizes));
  for (let l = 0; l < layers; l++) {
    const inLen = sizes[l];
    const out = sizes[l + 1];
    const stride = Math.ceil(out / 4) * 4;
    const w = new Float32Array(e.memory.buffer, e.tk_net_weights(net, l), inLen * stride);
    for (let j = 0; j < out; j++) for (let i = 0; i < inLen; i++) w[i * stride + j] = W[l][j * inLen + i];
    const b = new Float32Array(e.memory.buffer, e.tk_net_bias(net, l), stride);
    for (let j = 0; j < out; j++) b[j] = B[l][j];
  }
  const base = e.tk_alloc(Math.ceil(sizes[1] / 4) * 16);
  e.tk_set_prefix(net, put(Float64Array, shared), prefix, base);
  const suffix = put(Float64Array, suffixes.flat());
  const scores = e.tk_alloc(count * 8);
  const score = (n) => e.tk_score_all(net, base, prefix, suffix, sizes[0] - prefix, n, scores);
  score(count);
  const got = Array.from(new Float64Array(e.memory.buffer, scores, count));
  const off = got.map((g, i) => Math.abs(g - reference[i]) / Math.max(1, Math.abs(reference[i])));
  const worst = Math.max(...off);
  const ok = worst <= 1e-4;
  failed ||= !ok;
  const time = (n) => {
    let best = Infinity;
    for (let rep = 0; rep < 5; rep++) {
      const t = performance.now();
      for (let r = 0; r < 20000; r++) score(n);
      best = Math.min(best, ((performance.now() - t) / 20000 / n) * 1000);
    }
    return best.toFixed(3);
  };
  console.log(
    `${file}: max relative error ${worst.toExponential(2)} ${ok ? 'ok' : 'WRONG'}; ` +
      `us per scoring: ${time(1)} alone, ${time(4)} in fours`,
  );
}
process.exit(failed ? 1 : 0);
