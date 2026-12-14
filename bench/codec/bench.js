// bench/codec/bench.js — hand-written decoder for the trades.bin format (Node Buffer readers); best of 5, same checksum as bench.qz.
const fs = require("fs");
const buf = fs.readFileSync(process.argv[2] || "/tmp/codec/trades.bin");
function varint(b, p) { let v = 0, sh = 0, more = true; while (more) { const x = b[p++]; v |= (x & 127) << sh; sh += 7; more = x >= 128; } return [v, p]; }
function run(b) {
  let pos = 0, sum = 0;
  while (pos < b.length) {
    const n = b.readInt32LE(pos); let p = pos + 4;
    let id; [id, p] = varint(b, p);
    const ts = b.readInt32LE(p); p += 4;
    let vl; [vl, p] = varint(b, p);
    const venue = b.toString("latin1", p, p + vl); p += vl;
    let qty; [qty, p] = varint(b, p);
    p += 4;                                   // nested Price length
    let zz; [zz, p] = varint(b, p);
    const price = { mantissa: (zz >>> 1) ^ -(zz & 1), exponent: b[p] }; p += 1;
    const fee = b.readDoubleLE(p); p += 8;
    let cn; [cn, p] = varint(b, p);
    const curve = new Float64Array(cn);
    for (let i = 0; i < cn; i++) curve[i] = b.readDoubleLE(p + i * 8);
    const t = { id, ts, venue, qty, price, fee, curve };
    sum += t.id + t.ts % 1000 + t.venue.length + t.qty % 1000 + t.price.mantissa % 1000 + t.price.exponent +
           Math.trunc(t.fee) + Math.trunc(t.curve[0]) + t.curve.length;
    pos += 4 + n;
  }
  return sum;
}
let best = 1e9, r = 0;
for (let k = 0; k < 5; k++) { const t0 = process.hrtime.bigint(); r = run(buf); best = Math.min(best, Number(process.hrtime.bigint() - t0) / 1e6); }
console.log(`node : ${best.toFixed(1)} ms, ${Math.trunc(buf.length / 1048576 / (best / 1000))} MB/s, checksum ${r}`);
