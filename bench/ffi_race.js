// bench/ffi_race.js — bench/ffi_race.c for Node (V8): JS has no C structs, so AoS is one Float64Array with a
// 5-double stride (the C struct's layout) and SoA is five Float64Arrays. Same workload, same checksums.
// Usage: node bench/ffi_race.js
const N = 200000, STEPS = 50, DT = 0.005, F = 5;   // x, y, vx, vy, m
const now = () => Number(process.hrtime.bigint()) / 1e9;

function init_aos(ps, n) {
  for (let i = 0; i < n; i++) {
    const f = i / n, x = -1.8 + 3.6 * f, y = -1.5 + 3.0 * (((i * 97) % n) / n), o = i * F;
    ps[o] = x; ps[o + 1] = y; ps[o + 2] = 0.4 * y; ps[o + 3] = -0.4 * x; ps[o + 4] = 1.0 + 0.5 * f;
  }
}
function step_aos(ps, n, dt) {
  for (let i = 0; i < n; i++) {
    const o = i * F;
    let x = ps[o], y = ps[o + 1], vx = ps[o + 2], vy = ps[o + 3];
    const inv = 1.0 / (x * x + y * y + 0.25);
    vx = vx + ((-1.5 * x - 0.8 * y) * inv - 0.02 * vx) * dt;
    vy = vy + ((-1.5 * y + 0.8 * x) * inv - 0.02 * vy) * dt;
    x = x + vx * dt; y = y + vy * dt;
    if (x > 2.0) { x = 2.0; vx = -0.9 * vx; } else if (x < -2.0) { x = -2.0; vx = -0.9 * vx; }
    if (y > 2.0) { y = 2.0; vy = -0.9 * vy; } else if (y < -2.0) { y = -2.0; vy = -0.9 * vy; }
    ps[o] = x; ps[o + 1] = y; ps[o + 2] = vx; ps[o + 3] = vy;
  }
}
function checksum_aos(ps, n) {
  let s = 0.0;
  for (let i = 0; i < n; i++) {
    const o = i * F;
    s += ps[o] + ps[o + 1] + 0.5 * ps[o + 4] * (ps[o + 2] * ps[o + 2] + ps[o + 3] * ps[o + 3]);
  }
  return s;
}
function init_soa(xs, ys, vxs, vys, ms, n) {
  for (let i = 0; i < n; i++) {
    const f = i / n, x = -1.8 + 3.6 * f, y = -1.5 + 3.0 * (((i * 97) % n) / n);
    xs[i] = x; ys[i] = y; vxs[i] = 0.4 * y; vys[i] = -0.4 * x; ms[i] = 1.0 + 0.5 * f;
  }
}
function step_vx(vxs, xs, ys, dt, n) { for (let i = 0; i < n; i++) vxs[i] = vxs[i] + (-1.5 * xs[i] - 0.8 * ys[i] - 0.02 * vxs[i]) * dt; }
function step_vy(vys, xs, ys, dt, n) { for (let i = 0; i < n; i++) vys[i] = vys[i] + (-1.5 * ys[i] + 0.8 * xs[i] - 0.02 * vys[i]) * dt; }
function step_pos(pos, vel, dt, n) { for (let i = 0; i < n; i++) pos[i] = pos[i] + vel[i] * dt; }
function checksum_soa(xs, ys, vxs, vys, ms, n) {
  let s = 0.0;
  for (let i = 0; i < n; i++) s += xs[i] + ys[i] + 0.5 * ms[i] * (vxs[i] * vxs[i] + vys[i] * vys[i]);
  return s;
}

const psteps = N * STEPS;
const ps = new Float64Array(N * F);
init_aos(ps, N); for (let s = 0; s < STEPS; s++) step_aos(ps, N, DT);
let best_aos = 1e9, chk_aos = 0;
for (let r = 0; r < 3; r++) {
  init_aos(ps, N);
  const t0 = now();
  for (let s = 0; s < STEPS; s++) step_aos(ps, N, DT);
  best_aos = Math.min(best_aos, now() - t0);
  chk_aos = checksum_aos(ps, N);
}
const xs = new Float64Array(N), ys = new Float64Array(N), vxs = new Float64Array(N), vys = new Float64Array(N), ms = new Float64Array(N);
const soa_steps = () => {
  for (let s = 0; s < STEPS; s++) { step_vx(vxs, xs, ys, DT, N); step_vy(vys, xs, ys, DT, N); step_pos(xs, vxs, DT, N); step_pos(ys, vys, DT, N); }
};
init_soa(xs, ys, vxs, vys, ms, N); soa_steps();
let best_soa = 1e9, chk_soa = 0;
for (let r = 0; r < 3; r++) {
  init_soa(xs, ys, vxs, vys, ms, N);
  const t0 = now();
  soa_steps();
  best_soa = Math.min(best_soa, now() - t0);
  chk_soa = checksum_soa(xs, ys, vxs, vys, ms, N);
}
console.log(`AoS (Float64Array stride 5): ${(best_aos * 1e3).toFixed(3)} ms (${(psteps / (best_aos * 1e6)).toFixed(1)} M psteps/s) chk=${chk_aos}`);
console.log(`SoA (Float64Array x5): ${(best_soa * 1e3).toFixed(3)} ms (${(psteps / (best_soa * 1e6)).toFixed(1)} M psteps/s) chk=${chk_soa}`);
