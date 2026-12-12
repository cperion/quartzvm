// bench/actors_pipeline.js — bench/actors_pipeline.qz for Node: main splits the log into batches of lines ->
// parser worker turns lines into records -> aggregator worker counts statuses, sums bytes and latency, and
// tracks distinct paths -> summary back to main. Workers are linked by a MessageChannel (structured clone).
// Usage: node bench/actors_pipeline.js /tmp/access.log
const { Worker, isMainThread, parentPort, workerData, MessageChannel } = require("worker_threads");
const fs = require("fs");
const BATCH = 1000;

function parseLine(s) {
  const a = s.indexOf(" "), b = s.indexOf(" ", a + 1), c = s.indexOf(" ", b + 1);
  const d = s.indexOf(" ", c + 1), e = s.indexOf(" ", d + 1);
  let us = 0;
  for (let j = e + 1; j < s.length; j++) { const ch = s.charCodeAt(j); if (ch !== 46) us = us * 10 + (ch - 48); }
  return { path: s.slice(b + 1, c), status: parseInt(s.slice(c + 1, d), 10), bytes: parseInt(s.slice(d + 1, e), 10), us };
}

if (!isMainThread && workerData.role === "parser") {
  const out = workerData.port;
  parentPort.on("message", (m) => {
    if (m.kind === "end") { out.postMessage(m); out.close(); parentPort.close(); }
    else out.postMessage({ kind: "batch", recs: m.lines.map(parseLine) });
  });
} else if (!isMainThread && workerData.role === "aggregator") {
  const byStatus = new Int32Array(600), paths = new Set();
  let lines = 0, bytes = 0, us = 0;
  workerData.port.on("message", (m) => {
    if (m.kind === "end") {
      parentPort.postMessage({ lines, s200: byStatus[200], s201: byStatus[201], s304: byStatus[304],
        s404: byStatus[404], s500: byStatus[500], bytes, us, paths: paths.size });
      workerData.port.close();
      return;
    }
    for (const r of m.recs) { byStatus[r.status]++; paths.add(r.path); bytes += r.bytes; us += r.us; lines++; }
  });
} else {
  const src = fs.readFileSync(process.argv[2], "latin1");
  const runPipeline = () => new Promise((resolve) => {
    const { port1, port2 } = new MessageChannel();
    const agg = new Worker(__filename, { workerData: { role: "aggregator", port: port2 }, transferList: [port2] });
    const parser = new Worker(__filename, { workerData: { role: "parser", port: port1 }, transferList: [port1] });
    agg.once("message", (s) => { agg.terminate(); parser.terminate(); resolve(s); });
    let batch = [], start = 0;
    for (let i = src.indexOf("\n"); i >= 0; i = src.indexOf("\n", start)) {
      batch.push(src.slice(start, i));
      if (batch.length === BATCH) { parser.postMessage({ kind: "batch", lines: batch }); batch = []; }
      start = i + 1;
    }
    if (batch.length) parser.postMessage({ kind: "batch", lines: batch });
    parser.postMessage({ kind: "end" });
  });
  (async () => {
    let best = 1e9, s = null;
    for (let r = 0; r < 3; r++) {
      const t0 = process.hrtime.bigint();
      s = await runPipeline();
      best = Math.min(best, Number(process.hrtime.bigint() - t0) / 1e9);
    }
    console.log(`lines=${s.lines} 200=${s.s200} 201=${s.s201} 304=${s.s304} 404=${s.s404} 500=${s.s500} bytes=${s.bytes} us=${s.us} paths=${s.paths}`);
    console.log(`node pipeline: ${(best * 1000).toFixed(1)} ms`);
  })();
}
