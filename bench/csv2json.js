// bench/csv2json.js — examples/csv2json.qz written idiomatically for Node (same reader, value rules and output,
// byte-identical). The file is read as latin1 (one char per byte) so non-ASCII bytes pass through unchanged,
// exactly as in the Quartz and LuaJIT versions. Prints the best of 5 conversions.
// Usage: node bench/csv2json.js in.csv out.json
const fs = require("fs");

const ESC = { '"': '\\"', "\\": "\\\\", "\n": "\\n", "\r": "\\r", "\t": "\\t", "\b": "\\b", "\f": "\\f" };
const NEEDS_ESC = /[\x00-\x1f\x7f"\\]/;
const ESC_ALL = /[\x00-\x1f\x7f"\\]/g;
const escChar = (c) => ESC[c] || "\\u" + c.charCodeAt(0).toString(16).padStart(4, "0");
const jsonString = (t) => (NEEDS_ESC.test(t) ? t.replace(ESC_ALL, escChar) : t);
const NUMBER = /^-?(0|[1-9]\d*)(\.\d+)?([eE][+-]?\d+)?$/;

function csvToJson(s) {
  const n = s.length;
  const out = [];
  const keys = [];
  let header = true, col = 0, rows = 0, i = 0;
  const field = (t) => {
    if (header) { keys.push('"' + jsonString(t) + '": '); col++; return; }
    col++;
    if (col > keys.length) throw new Error("row has more fields than the header");
    out.push(col === 1 ? (rows === 0 ? "[\n  {" : ",\n  {") : ", ", keys[col - 1]);
    if (t === "") out.push("null");
    else if (t === "true" || t === "false" || NUMBER.test(t)) out.push(t);
    else out.push('"', jsonString(t), '"');
  };
  const row = () => {
    if (header) header = false;
    else {
      if (col !== keys.length) throw new Error("row field count differs from the header");
      out.push("}");
      rows++;
    }
    col = 0;
  };
  while (i < n) {
    let t;
    if (s.charCodeAt(i) === 34) {
      let j = i + 1, parts = null;
      for (;;) {
        const q = s.indexOf('"', j);
        if (q < 0) throw new Error("unterminated quoted field");
        if (s.charCodeAt(q + 1) === 34) { (parts ||= []).push(s.slice(j, q + 1)); j = q + 2; }
        else { t = parts ? (parts.push(s.slice(j, q)), parts.join("")) : s.slice(j, q); i = q + 1; break; }
      }
    } else {
      let j = i;
      while (j < n) { const c = s.charCodeAt(j); if (c === 44 || c === 10 || c === 13) break; j++; }
      t = s.slice(i, j);
      i = j;
    }
    field(t);
    if (i >= n) row();
    else {
      const c = s.charCodeAt(i);
      if (c === 44) { i++; if (i >= n) { field(""); row(); } }
      else if (c === 10 || c === 13) { if (c === 13) i++; if (s.charCodeAt(i) === 10) i++; row(); }
      else throw new Error("unexpected byte after a quoted field");
    }
  }
  out.push(rows === 0 ? "[]\n" : "\n]\n");
  return out.join("");
}

const src = fs.readFileSync(process.argv[2], "latin1");
let best = 1e9, res = null;
for (let k = 0; k < 5; k++) {
  const t0 = process.hrtime.bigint();
  res = csvToJson(src);
  best = Math.min(best, Number(process.hrtime.bigint() - t0) / 1e9);
}
fs.writeFileSync(process.argv[3], res, "latin1");
process.stderr.write(`node: ${(best * 1000).toFixed(1)} ms, ${(src.length / 1048576 / best).toFixed(1)} MB/s\n`);
