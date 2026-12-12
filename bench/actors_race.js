// bench/actors_race.js — bench/actors_race.qz for Node: worker_threads with postMessage (structured clone).
//   1. ping-pong: R round trips of a small record between the main thread and a worker (message latency)
//   2. parallel pi: 400M integration steps split over 4 workers (spawn, send, parallel compute)
// Usage: node bench/actors_race.js
const { Worker, isMainThread, parentPort } = require("worker_threads");
const R = 100000, STEPS = 400000000, W = 4;

if (!isMainThread) {
  parentPort.on("message", (m) => {
    if (m.kind === "ping") parentPort.postMessage({ n: m.n + 1 });
    else if (m.kind === "pi") {
      let acc = 0.0;
      const dx = m.dx;
      for (let i = m.lo; i < m.hi; i++) { const x = (i + 0.5) * dx; acc += 4.0 / (1.0 + x * x); }
      parentPort.postMessage({ part: acc * dx });
    } else process.exit(0);
  });
} else {
  const now = () => Number(process.hrtime.bigint()) / 1e9;
  const pingRound = (w) => new Promise((resolve) => {
    let i = 0;
    w.on("message", function h(m) {
      i = m.n;
      if (i < R) w.postMessage({ kind: "ping", n: i });
      else { w.off("message", h); resolve(); }
    });
    w.postMessage({ kind: "ping", n: 0 });
  });
  (async () => {
    const p = new Worker(__filename);
    let best_pp = 1e9;
    for (let r = 0; r < 3; r++) { const t0 = now(); await pingRound(p); best_pp = Math.min(best_pp, now() - t0); }
    await p.terminate();

    let best_pi = 1e9, pi = 0;
    for (let r = 0; r < 3; r++) {
      const t0 = now();
      const dx = 1.0 / STEPS, chunk = STEPS / W;
      const parts = await Promise.all([...Array(W).keys()].map((k) => new Promise((resolve) => {
        const w = new Worker(__filename);
        w.once("message", (m) => { w.terminate(); resolve(m.part); });
        w.postMessage({ kind: "pi", lo: k * chunk, hi: (k + 1) * chunk, dx });
      })));
      best_pi = Math.min(best_pi, now() - t0);
      pi = parts.reduce((a, b) => a + b, 0);
    }
    console.log(`ping-pong: ${(best_pp * 1e6 / R).toFixed(3)} us per round trip (${(R / best_pp / 1000).toFixed(1)} k round trips/s)`);
    console.log(`parallel pi: ${(best_pi * 1000).toFixed(1)} ms, pi = ${pi}`);
  })();
}
