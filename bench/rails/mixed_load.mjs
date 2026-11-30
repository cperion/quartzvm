// bench/rails/mixed_load.mjs — Keep-alive HTTP/1.1 mixed read/write load & consistency verifier
import net from "node:net";

const port = Number(process.argv[2] || 18900);
const totalReqs = Number(process.argv[3] || 4000);
const concurrency = Number(process.argv[4] || 32);
const writePct = Number(process.argv[5] || 10);
const label = process.argv[6] || `port=${port}`;

function tryTakeResponse(buf) {
  const hdrEnd = buf.indexOf("\r\n\r\n");
  if (hdrEnd < 0) return null;
  const hdrStr = buf.slice(0, hdrEnd).toString("latin1");
  const firstLineEnd = hdrStr.indexOf("\r\n");
  const statusLine = firstLineEnd < 0 ? hdrStr : hdrStr.slice(0, firstLineEnd);
  const sp = statusLine.indexOf(" ");
  const status = sp >= 0 ? parseInt(statusLine.slice(sp + 1, sp + 4), 10) : 0;
  let clen = 0;
  for (const line of hdrStr.split("\r\n").slice(1)) {
    const colon = line.indexOf(":");
    if (colon > 0 && line.slice(0, colon).trim().toLowerCase() === "content-length") {
      clen = parseInt(line.slice(colon + 1).trim(), 10) || 0;
    }
  }
  const totalLen = hdrEnd + 4 + clen;
  if (buf.length < totalLen) return null;
  return {
    status,
    body: buf.slice(hdrEnd + 4, totalLen).toString("utf8"),
    rest: buf.slice(totalLen),
  };
}

function singleRequest(p, rawReq) {
  return new Promise((resolve, reject) => {
    const sock = net.createConnection({ host: "127.0.0.1", port: p });
    let buf = Buffer.alloc(0);
    let done = false;
    sock.setNoDelay(true);
    sock.on("connect", () => sock.write(rawReq));
    sock.on("data", (chunk) => {
      buf = buf.length === 0 ? chunk : Buffer.concat([buf, chunk]);
      const parsed = tryTakeResponse(buf);
      if (parsed && !done) {
        done = true;
        sock.end();
        resolve(parsed);
      }
    });
    sock.on("error", (err) => { if (!done) { done = true; reject(err); } });
    sock.on("end", () => { if (!done) { done = true; reject(new Error("unexpected EOF")); } });
  });
}

let issued = 0;
let readsOk = 0;
let writesOk = 0;
let failed = 0;
const createdIds = new Set();
const latMs = new Float64Array(totalReqs);
let latN = 0;

function nextPayload() {
  if (issued >= totalReqs) return null;
  const idx = issued++;
  if ((idx % 100) < writePct) {
    const body = `title=Mixed+${idx}&body=worker+write+${idx}`;
    return {
      isWrite: true,
      raw: `POST /api/posts HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: ${body.length}\r\n\r\n${body}`,
    };
  }
  if ((idx % 5) === 0) {
    return {
      isWrite: false,
      raw: "GET /api/posts/2 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n",
    };
  }
  return {
    isWrite: false,
    raw: "GET /posts HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n",
  };
}

function runWorkerConn() {
  return new Promise((resolve) => {
    let sock = null;
    let buf = Buffer.alloc(0);
    let current = null;
    let tReq = 0n;
    let connFailures = 0;

    function connect() {
      if (issued >= totalReqs && !current) {
        resolve();
        return;
      }
      sock = net.createConnection({ host: "127.0.0.1", port });
      sock.setNoDelay(true);
      buf = Buffer.alloc(0);
      sock.on("connect", () => {
        connFailures = 0;
        sendNext();
      });
      sock.on("data", (chunk) => {
        buf = buf.length === 0 ? chunk : Buffer.concat([buf, chunk]);
        while (current) {
          const parsed = tryTakeResponse(buf);
          if (!parsed) break;
          buf = parsed.rest;
          const dtMs = Number(process.hrtime.bigint() - tReq) / 1e6;
          if (latN < latMs.length) latMs[latN++] = dtMs;
          if (current.isWrite) {
            if (parsed.status === 201) {
              try {
                const j = JSON.parse(parsed.body);
                if (typeof j.id === "number") createdIds.add(j.id);
                writesOk++;
              } catch (_) {
                failed++;
              }
            } else {
              failed++;
            }
          } else {
            if (parsed.status === 200) readsOk++;
            else failed++;
          }
          current = null;
          sendNext();
        }
      });
      sock.on("error", () => {
        if (current) { failed++; current = null; }
        connFailures++;
        if (connFailures >= 5 || issued >= totalReqs) resolve();
        else setTimeout(connect, 10);
      });
      sock.on("close", () => {
        if (current) {
          failed++;
          current = null;
          if (issued < totalReqs) connect();
          else resolve();
        }
      });
    }

    function sendNext() {
      const req = nextPayload();
      if (!req) {
        if (sock) sock.end();
        resolve();
        return;
      }
      current = req;
      tReq = process.hrtime.bigint();
      sock.write(req.raw);
    }

    connect();
  });
}

const t0 = process.hrtime.bigint();
const conns = [];
for (let i = 0; i < concurrency; i++) conns.push(runWorkerConn());
await Promise.all(conns);
const totalSec = Number(process.hrtime.bigint() - t0) / 1e9;
const rps = (readsOk + writesOk + failed) / totalSec;

const sorted = Array.from(latMs.slice(0, latN)).sort((a, b) => a - b);
const pct = (p) => (sorted.length === 0 ? 0 : sorted[Math.min(sorted.length - 1, Math.floor(sorted.length * p))]);

// Verify across 8 connections that every worker observes the exact committed post count
const expectedCount = 2 + writesOk;
let verifyOk = createdIds.size === writesOk;
let verifyDetail = `expected=${expectedCount},unique=${createdIds.size}`;
for (let k = 0; k < 8; k++) {
  const res = await singleRequest(port, "GET /api/posts HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n");
  if (res.status !== 200) {
    verifyOk = false;
    verifyDetail = `status=${res.status}`;
    break;
  }
  const arr = JSON.parse(res.body);
  if (arr.length !== expectedCount) {
    verifyOk = false;
    verifyDetail = `worker_saw=${arr.length},expected=${expectedCount}`;
    break;
  }
  const html = await singleRequest(port, "GET /posts HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n");
  if (html.status !== 200 || !html.body.includes(`/posts/${expectedCount}`)) {
    verifyOk = false;
    verifyDetail = `html_cache_stale_for_${expectedCount}`;
    break;
  }
}

printfLine();

function printfLine() {
  const verStr = verifyOk ? `ok(${expectedCount})` : `MISMATCH(${verifyDetail})`;
  console.log(
    `${label.padEnd(28)} ${rps.toFixed(2).padStart(10)} req/s  ` +
    `(reads=${readsOk}, writes=${writesOk}, failed=${failed}, p50=${pct(0.5).toFixed(2)}ms, p99=${pct(0.99).toFixed(2)}ms, verified=${verStr})`
  );
}

if (!verifyOk) process.exit(2);
