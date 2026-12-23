// Checks the transformer kernel's wasm build (kernels/build_web.sh) against
// a plain float64 JavaScript forward pass of a random encoder, and times
// it on the shapes of the value net and the belief net:
//   node kernels/web/check_transformer.mjs web/transformer_kernel.wasm
// Exits non-zero when its output is off (beyond float32 rounding).
import fs from 'fs';

const [NORM1_W, NORM1_B, QKV_W, QKV_B, OUT_W, OUT_B, NORM2_W, NORM2_B,
  UP_W, UP_B, DOWN_W, DOWN_B] = [...Array(12).keys()];
let seed = 7;
const rnd = () => (seed = (seed * 1103515245 + 12345) % 2147483648) / 2147483648 - 0.5;

function sizes(d) {
  return [d, d, 3 * d * d, 3 * d, d * d, d, d, d, 2 * d * d, 2 * d, 2 * d * d, d];
}

// Weights as the kernel stores them: matrices transposed (inputs x outputs).
function randomNet(d, layers) {
  return Array.from({ length: layers }, () =>
    sizes(d).map((n, which) =>
      Float32Array.from({ length: n }, () =>
        which === NORM1_W || which === NORM2_W ? 1 + rnd() * 0.2 : rnd() * 0.3,
      ),
    ),
  );
}

function norm(x, w, b) {
  const d = x.length;
  const mean = x.reduce((s, v) => s + v, 0) / d;
  const variance = x.reduce((s, v) => s + (v - mean) ** 2, 0) / d;
  const inv = 1 / Math.sqrt(variance + 1e-5);
  return x.map((v, i) => (v - mean) * inv * w[i] + b[i]);
}

function linear(x, wt, b, outputs) {
  const y = Array.from(b);
  for (let i = 0; i < x.length; i++) {
    for (let o = 0; o < outputs; o++) y[o] += x[i] * wt[i * outputs + o];
  }
  return y;
}

// Pre-norm layers: x += out(attention(norm1(x))); x += down(relu(up(norm2(x)))).
function reference(net, d, heads, tokens) {
  let x = tokens.map((t) => Array.from(t));
  const width = d / heads;
  for (const p of net) {
    const qkv = x.map((t) => linear(norm(t, p[NORM1_W], p[NORM1_B]), p[QKV_W], p[QKV_B], 3 * d));
    const attended = qkv.map((q) => {
      const a = new Array(d).fill(0);
      for (let h = 0; h < heads; h++) {
        const from = h * width;
        const scores = qkv.map((k) => {
          let dot = 0;
          for (let i = 0; i < width; i++) dot += q[from + i] * k[d + from + i];
          return dot / Math.sqrt(width);
        });
        const top = Math.max(...scores);
        const e = scores.map((s) => Math.exp(s - top));
        const z = e.reduce((s, v) => s + v, 0);
        qkv.forEach((v, u) => {
          for (let i = 0; i < width; i++) a[from + i] += (e[u] / z) * v[2 * d + from + i];
        });
      }
      return a;
    });
    x = x.map((t, r) => {
      const delta = linear(attended[r], p[OUT_W], p[OUT_B], d);
      const mid = t.map((v, i) => v + delta[i]);
      const hidden = linear(norm(mid, p[NORM2_W], p[NORM2_B]), p[UP_W], p[UP_B], 2 * d)
        .map((v) => Math.max(0, v));
      const down = linear(hidden, p[DOWN_W], p[DOWN_B], d);
      return mid.map((v, i) => v + down[i]);
    });
  }
  return x;
}

const randomPositions = (batch, tokens, d) =>
  Array.from({ length: batch }, () =>
    Array.from({ length: tokens }, () => Array.from({ length: d }, () => rnd() * 2)),
  );

async function load(file, net, d, heads) {
  const { instance } = await WebAssembly.instantiate(fs.readFileSync(file), {});
  const e = instance.exports;
  const handle = e.tf_new(d, heads, net.length);
  net.forEach((p, l) =>
    p.forEach((values, which) =>
      new Float32Array(e.memory.buffer, e.tf_param(handle, l, which), values.length).set(values),
    ),
  );
  if (e.tf_set_mode(handle, 0) !== 1) throw new Error('tf_set_mode failed');
  return { e, handle };
}

function encode({ e, handle }, d, positions, allTokens) {
  const tokens = positions[0].length;
  const n = positions.length * tokens * d;
  const at = e.tk_alloc(n * 8);
  new Float64Array(e.memory.buffer, at, n).set(positions.flat(2));
  e.tf_encode(handle, positions.length, tokens, at, allTokens ? 1 : 0);
  // tf_encode may grow the memory: a new buffer.
  return new Float64Array(e.memory.buffer, at, n);
}

let failed = false;
for (const file of process.argv.slice(2)) {
  if (!WebAssembly.validate(fs.readFileSync(file))) {
    console.log(`${file}: not supported by this runtime, skipped`);
    continue;
  }
  // Correctness: a small encoder on 5 positions of 19 tokens (the value
  // net's) and one of 63 (the belief net's: 15 and one per move).
  const [d, heads, layers] = [32, 4, 2];
  const net = randomNet(d, layers);
  const kernel = await load(file, net, d, heads);
  let worst = 0;
  for (const [batch, tokens] of [[5, 19], [1, 63]]) {
    const positions = randomPositions(batch, tokens, d);
    const out = encode(kernel, d, positions, true).slice();
    const first = encode(kernel, d, positions, false);
    positions.forEach((position, n) => {
      reference(net, d, heads, position).forEach((token, t) => {
        token.forEach((v, i) => {
          const at = (n * tokens + t) * d + i;
          worst = Math.max(worst, Math.abs(out[at] - v) / (1 + Math.abs(v)));
          if (t === 0) worst = Math.max(worst, Math.abs(first[at] - v) / (1 + Math.abs(v)));
        });
      });
    });
  }
  const ok = worst < 1e-4;
  if (!ok) failed = true;

  // Speed, both nets of dim 128, 4 heads, 4 layers: 56 leaves of 20 tokens,
  // token 0 only; the belief after 48 moves, all tokens.
  const big = await load(file, randomNet(128, 4), 128, 4);
  const time = (batch, tokens, allTokens) => {
    const positions = randomPositions(batch, tokens, 128);
    let best = Infinity;
    for (let i = 0; i < 5; i++) {
      const start = performance.now();
      encode(big, 128, positions, allTokens);
      best = Math.min(best, performance.now() - start);
    }
    return ((best / batch) * 1000).toFixed(0);
  };
  console.log(
    `${file}: max relative error ${worst.toExponential(2)} ${ok ? 'ok' : 'FAILED'}; ` +
      `${time(56, 20, false)} us per leaf, ${time(1, 63, true)} us per belief`,
  );
}
process.exit(failed ? 1 : 0);
