// bench/rails/rails_bench.mjs — Apples-to-apples Bun (1.3+) & Node (22+) comparison
// against examples/quartz_rails.qz and bench/rails/rails_uncached.qz.
//
// Subcommands:
//   inproc [N] [--warmup W]         -- exact 4-req rotating mix from quartz_rails.qz (versioned cache + SQLite)
//   uncached [N] [--warmup W]       -- 20 seeded posts, caching OFF, full HTML/JSON render + SQLite on every req
//   serve [port] [workers] [db]     -- live HTTP/1.1 server (Bun.serve or node:http + cluster)

const isBun = typeof Bun !== "undefined";

async function loadSqlite() {
  if (isBun) {
    const bunMod = "bun:" + "sqlite";
    const { Database } = await import(bunMod);
    return {
      open(path) {
        const db = new Database(path);
        db.exec("PRAGMA journal_mode = WAL; PRAGMA busy_timeout = 2000;");
        return {
          exec: (s) => db.exec(s),
          close: () => db.close(),
          prep(sql) {
            const st = db.query(sql);
            return {
              get: (...a) => st.get(...a),
              all: (...a) => st.all(...a),
              run: (...a) => st.run(...a),
            };
          },
        };
      },
    };
  }
  const nodeMod = "node:" + "sqlite";
  const { DatabaseSync } = await import(nodeMod);
  return {
    open(path) {
      const db = new DatabaseSync(path);
      db.exec("PRAGMA journal_mode = WAL; PRAGMA busy_timeout = 2000;");
      return {
        exec: (s) => db.exec(s),
        close: () => db.close(),
        prep(sql) {
          const st = db.prepare(sql);
          return {
            get: (...a) => st.get(...a),
            all: (...a) => st.all(...a),
            run: (...a) => st.run(...a),
          };
        },
      };
    },
  };
}

// ----------------------------------------------------------------------------
// 1. Text escaping, URL decoding, query/form parsing (exact parity with quartz_rails.qz)
// ----------------------------------------------------------------------------

function htmlEscape(v) {
  const s = typeof v === "string" ? v : String(v);
  let out = "";
  let last = 0;
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    let rep = null;
    if (c === 38) rep = "&amp;";
    else if (c === 60) rep = "&lt;";
    else if (c === 62) rep = "&gt;";
    else if (c === 34) rep = "&quot;";
    else if (c === 39) rep = "&#39;";
    if (rep !== null) {
      if (i > last) out += s.slice(last, i);
      out += rep;
      last = i + 1;
    }
  }
  if (last === 0) return s;
  return last < s.length ? out + s.slice(last) : out;
}

function hexDigit(c) {
  if (c >= 48 && c <= 57) return c - 48;
  if (c >= 65 && c <= 70) return c - 55;
  if (c >= 97 && c <= 102) return c - 87;
  return -1;
}

function urlDecode(s) {
  if (!s.includes("+") && !s.includes("%")) return s;
  let out = "";
  for (let i = 0; i < s.length; ) {
    const c = s.charCodeAt(i);
    if (c === 43) {
      out += " ";
      i++;
    } else if (c === 37 && i + 2 < s.length) {
      const h1 = hexDigit(s.charCodeAt(i + 1));
      const h2 = hexDigit(s.charCodeAt(i + 2));
      if (h1 >= 0 && h2 >= 0) {
        out += String.fromCharCode(h1 * 16 + h2);
        i += 3;
      } else {
        out += s[i++];
      }
    } else {
      out += s[i++];
    }
  }
  return out;
}

function parsePairs(s) {
  const out = [];
  let i = 0;
  const n = s.length;
  while (i < n) {
    let amp = s.indexOf("&", i);
    if (amp < 0) amp = n;
    const eq = s.indexOf("=", i);
    if (eq >= 0 && eq < amp) {
      out.push(urlDecode(s.slice(i, eq)), urlDecode(s.slice(eq + 1, amp)));
    } else if (amp > i) {
      out.push(urlDecode(s.slice(i, amp)), "");
    }
    i = amp + 1;
  }
  return out;
}

function pairGet(ps, name) {
  for (let i = 0; i < ps.length; i += 2) {
    if (ps[i] === name) return ps[i + 1];
  }
  return null;
}

function parseUint(s) {
  if (s === null || s === undefined || s.length === 0 || s.length > 9) return -1;
  let v = 0;
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    if (c < 48 || c > 57) return -1;
    v = v * 10 + (c - 48);
  }
  return v;
}

const blank = (s) => s === null || s === undefined || s.trim().length === 0;

// ----------------------------------------------------------------------------
// 2. HTTP/1.1 wire parser & serializer (exact parity with quartz_rails.qz)
// ----------------------------------------------------------------------------

const MAX_HEADER = 8192;
const MAX_BODY = 1048576;

function reason(code) {
  switch (code) {
    case 200: return "OK";
    case 201: return "Created";
    case 204: return "No Content";
    case 303: return "See Other";
    case 400: return "Bad Request";
    case 404: return "Not Found";
    case 405: return "Method Not Allowed";
    case 413: return "Payload Too Large";
    case 422: return "Unprocessable Content";
    case 431: return "Request Header Fields Too Large";
    case 501: return "Not Implemented";
    default: return "Status";
  }
}

class Request {
  constructor(method, path, qs, headers, body, keepAlive) {
    this.method = method;
    this.path = path;
    this.qs = qs;
    this.headers = headers;
    this.body = body;
    this.keepAlive = keepAlive;
    this.formPs = null;
    this.queryPs = null;
  }
  header(name) {
    return pairGet(this.headers, name);
  }
  form(name) {
    if (this.formPs === null) {
      const ct = pairGet(this.headers, "content-type");
      this.formPs = ct !== null && ct.startsWith("application/x-www-form-urlencoded")
        ? parsePairs(this.body)
        : [];
    }
    return pairGet(this.formPs, name);
  }
  query(name) {
    if (this.queryPs === null) this.queryPs = parsePairs(this.qs);
    return pairGet(this.queryPs, name);
  }
}

function parseRequest(buf, off) {
  const he = buf.indexOf("\r\n\r\n", off);
  if (he < 0) {
    if (buf.length - off > MAX_HEADER) return [431, null, off];
    return ["more", null, off];
  }
  if (he - off > MAX_HEADER) return [431, null, off];
  const le = buf.indexOf("\r\n", off);
  const sp1 = buf.indexOf(" ", off);
  if (sp1 <= off || sp1 > le) return [400, null, off];
  const sp2 = buf.indexOf(" ", sp1 + 1);
  if (sp2 <= sp1 + 1 || sp2 > le) return [400, null, off];
  const method = buf.slice(off, sp1);
  const target = buf.slice(sp1 + 1, sp2);
  const version = buf.slice(sp2 + 1, le);
  if (!(version === "HTTP/1.1" || version === "HTTP/1.0") || target.charCodeAt(0) !== 47) {
    return [400, null, off];
  }
  const headers = [];
  let clen = 0;
  let connV = "";
  let p = le + 2;
  while (p < he) {
    let e = buf.indexOf("\r\n", p);
    if (e < 0 || e > he) e = he;
    const colon = buf.indexOf(":", p);
    if (colon < 0 || colon > e) return [400, null, off];
    const name = buf.slice(p, colon).toLowerCase();
    const value = buf.slice(colon + 1, e).trim();
    if (name === "transfer-encoding") return [501, null, off];
    if (name === "content-length") {
      clen = parseUint(value);
      if (clen < 0) return [400, null, off];
      if (clen > MAX_BODY) return [413, null, off];
    }
    if (name === "connection") connV = value.toLowerCase();
    headers.push(name, value);
    p = e + 2;
  }
  const bodyAt = he + 4;
  if (buf.length - bodyAt < clen) return ["more", null, off];
  const q = target.indexOf("?");
  const keep = version === "HTTP/1.1" ? connV !== "close" : connV === "keep-alive";
  const req = new Request(
    method,
    q < 0 ? target : target.slice(0, q),
    q < 0 ? "" : target.slice(q + 1),
    headers,
    clen > 0 ? buf.slice(bodyAt, bodyAt + clen) : "",
    keep,
  );
  return ["ok", req, bodyAt + clen];
}

const mkRes = (status, ctype, body, extra = "") => ({ status, ctype, body, extra });
const htmlRes = (body) => mkRes(200, "text/html; charset=utf-8", body);
const plainRes = (body) => mkRes(200, "text/plain; charset=utf-8", body);
const withHeader = (res, k, v) => { res.extra += `${k}: ${v}\r\n`; return res; };
const withStatus = (code, res) => { res.status = code; return res; };
const redirect = (path) => withHeader(mkRes(303, "text/plain; charset=utf-8", ""), "Location", path);
const created = (path, res) => withHeader(withStatus(201, res), "Location", path);

function serializeInto(res, keep, isHead) {
  const conn = keep ? "keep-alive" : "close";
  const head =
    `HTTP/1.1 ${res.status} ${reason(res.status)}\r\n` +
    `Content-Type: ${res.ctype}\r\n` +
    `Content-Length: ${res.body.length}\r\n` +
    `Connection: ${conn}\r\n` +
    `Server: Quartz-Rails\r\n` +
    `${res.extra}\r\n`;
  return isHead ? head : head + res.body;
}

// ----------------------------------------------------------------------------
// 3. HTML Builders + Router + Versioned Cache + SQLite App
// ----------------------------------------------------------------------------

function renderPage(title, inner) {
  return (
    `<!doctype html><html><head><meta charset="utf-8"><title>${htmlEscape(title)}</title></head>` +
    `<body><nav><a href="/posts">Posts</a> | <a href="/posts/new">New post</a> | <a href="/api/posts">JSON</a></nav>` +
    `<main>${inner}</main></body></html>`
  );
}

function renderPostCard(id, title) {
  return `<li><a href="/posts/${id}">${htmlEscape(title)}</a></li>`;
}

function renderPostForm(action, method, title, body, errors) {
  let out = "";
  if (errors.length > 0) {
    out += `<ul class="errors">`;
    for (let i = 0; i < errors.length; i++) out += `<li>${htmlEscape(errors[i])}</li>`;
    out += `</ul>`;
  }
  out += `<form method="post" action="${htmlEscape(action)}">`;
  if (method !== "POST") out += `<input type="hidden" name="_method" value="${htmlEscape(method)}">`;
  out += `<input name="title" value="${htmlEscape(title)}"><textarea name="body">${htmlEscape(body)}</textarea><button>Save</button></form>`;
  return out;
}

class HaltError {
  constructor(res) { this.res = res; }
}
function halt(code, msg) { throw new HaltError(withStatus(code, plainRes(msg))); }
function haltWith(res) { throw new HaltError(res); }

function splitPath(p) {
  const segs = [];
  let i = 1;
  while (i <= p.length) {
    let e = p.indexOf("/", i);
    if (e < 0) e = p.length;
    if (e > i) segs.push(p.slice(i, e));
    i = e + 1;
  }
  return segs;
}

function matches(pat, segs) {
  if (pat.length !== segs.length) return false;
  for (let i = 0; i < pat.length; i++) {
    const ps = pat[i];
    if (ps.charCodeAt(0) !== 58 && ps !== segs[i]) return false;
  }
  return true;
}

function paramAt(pat, segs, k) {
  let seen = 0;
  for (let i = 0; i < pat.length; i++) {
    if (pat[i].charCodeAt(0) === 58) {
      if (seen === k) return urlDecode(segs[i]);
      seen++;
    }
  }
  return null;
}

const METRIC_ROWS = 2048;

function setupDb(db, nExtra) {
  db.exec("CREATE TABLE IF NOT EXISTS posts (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, body TEXT NOT NULL);");
  const row = db.prep("SELECT count(*) AS c FROM posts;").get();
  if (row.c === 0) {
    const ins = db.prep("INSERT INTO posts (title, body) VALUES (?, ?);");
    ins.run("Hello, Quartz on Rails", "A tiny framework in one file, served by Quartz actors.");
    ins.run("Fast by construction", "Routing, SQLite and HTML compile down to straight-line native code.");
    if (nExtra > 2) {
      for (let i = 3; i <= nExtra; i++) {
        const tag = i % 5 === 0 ? " <script>&\"'" : "";
        ins.run(`Post #${i}${tag}`, `Body for post #${i} with text & "quotes" <tag>.`);
      }
    }
  }
  db.exec("CREATE TABLE IF NOT EXISTS metrics (id INTEGER PRIMARY KEY, views REAL NOT NULL, rev REAL NOT NULL);");
  db.exec("CREATE TABLE IF NOT EXISTS metric_cols (k TEXT PRIMARY KEY, buf BLOB NOT NULL);");
  const mrow = db.prep("SELECT count(*) AS c FROM metrics;").get();
  if (mrow.c === 0) {
    const insM = db.prep("INSERT OR IGNORE INTO metrics (id, views, rev) VALUES (?, ?, ?);");
    const insC = db.prep("INSERT OR IGNORE INTO metric_cols (k, buf) VALUES (?, ?);");
    const vs = new Float64Array(METRIC_ROWS);
    const rs = new Float64Array(METRIC_ROWS);
    db.exec("BEGIN IMMEDIATE;");
    try {
      for (let i = 0; i < METRIC_ROWS; i++) {
        const v = (i % 97) + 1;
        const r = ((i % 53) + 1) * 0.25;
        vs[i] = v;
        rs[i] = r;
        insM.run(i + 1, v, r);
      }
      insC.run("v", new Uint8Array(vs.buffer));
      insC.run("r", new Uint8Array(rs.buffer));
      db.exec("COMMIT;");
    } catch (e) {
      try { db.exec("ROLLBACK;"); } catch (_) {}
      throw e;
    }
  }
}

function toF64View(buf) {
  const n = buf.byteLength >> 3;
  if ((buf.byteOffset & 7) === 0) {
    return new Float64Array(buf.buffer, buf.byteOffset, n);
  }
  const out = new Float64Array(n);
  new Uint8Array(out.buffer).set(new Uint8Array(buf.buffer, buf.byteOffset, n * 8));
  return out;
}

function makeApp(db, { useCache = true } = {}) {
  const postsIndex = db.prep("SELECT id, title FROM posts ORDER BY id;");
  const postsFull = db.prep("SELECT id, title, body FROM posts ORDER BY id LIMIT ?;");
  const postById = db.prep("SELECT title, body FROM posts WHERE id = ?;");
  const insertPost = db.prep("INSERT INTO posts (title, body) VALUES (?, ?);");
  const updatePost = db.prep("UPDATE posts SET title = ?, body = ? WHERE id = ?;");
  const deletePost = db.prep("DELETE FROM posts WHERE id = ?;");
  const dataVersion = db.prep("PRAGMA data_version;");
  const lastId = db.prep("SELECT last_insert_rowid() AS id;");
  const statsSql = db.prep("SELECT count(*) AS n, sum(views) AS views, sum(views * rev) AS revenue FROM metrics;");
  const colByKey = db.prep("SELECT buf FROM metric_cols WHERE k = ?;");

  const cache = { map: new Map(), hits: 0, misses: 0 };
  function cached(key, verNum, fn) {
    if (!useCache) return fn();
    const cur = cache.map.get(key);
    if (cur !== undefined && cur.ver === verNum) {
      cache.hits++;
      return cur.val;
    }
    cache.misses++;
    const val = fn();
    cache.map.set(key, { ver: verNum, val });
    return val;
  }

  const ver = { list: 1, rows: [], gen: 0, seen: -1 };
  const rowVer = (id) => ver.gen * 1048576 + (id < ver.rows.length ? ver.rows[id] : 0);
  function touch(id) {
    while (ver.rows.length <= id) ver.rows.push(0);
    ver.rows[id]++;
    ver.list++;
  }

  function validate(req) {
    const errors = [];
    const title = req.form("title");
    if (blank(title)) errors.push("Title can't be blank");
    if (title !== null && title.length > 120) errors.push("Title is too long (120 characters max)");
    if (blank(req.form("body"))) errors.push("Body can't be blank");
    return errors;
  }

  function postId(s) {
    const id = parseUint(s);
    if (id < 0) halt(404, "Post not found");
    return id;
  }

  function index() {
    return htmlRes(cached("index", ver.list, () => {
      let cards = "";
      const rows = postsIndex.all();
      for (let i = 0; i < rows.length; i++) {
        const r = rows[i];
        cards += cached("card:" + r.id, rowVer(r.id), () => renderPostCard(r.id, r.title));
      }
      return renderPage("Posts", `<h1>Posts</h1><ul>${cards}</ul>`);
    }));
  }

  function show(req, ids) {
    const id = postId(ids);
    return htmlRes(cached("show:" + ids, rowVer(id), () => {
      const r = postById.get(id);
      if (r === undefined) halt(404, "Post not found");
      const inner =
        `<article><h1>${htmlEscape(r.title)}</h1><p>${htmlEscape(r.body)}</p></article>` +
        `<p><a href="/posts/${ids}/edit">Edit</a></p>` +
        `<form method="post" action="/posts/${htmlEscape(ids)}">` +
        `<input type="hidden" name="_method" value="DELETE"><button>Delete</button></form>`;
      return renderPage(r.title, inner);
    }));
  }

  function newPost() {
    return htmlRes(renderPage("New post", `<h1>New post</h1>${renderPostForm("/posts", "POST", "", "", [])}`));
  }

  function create(req) {
    const errors = validate(req);
    if (errors.length > 0) {
      return withStatus(422, htmlRes(renderPage("New post", `<h1>New post</h1>${renderPostForm("/posts", "POST", req.form("title"), req.form("body"), errors)}`)));
    }
    insertPost.run(req.form("title"), req.form("body"));
    const id = lastId.get().id;
    touch(id);
    return redirect("/posts/" + id);
  }

  function edit(req, ids) {
    const id = postId(ids);
    const r = postById.get(id);
    if (r === undefined) halt(404, "Post not found");
    return htmlRes(renderPage("Edit", `<h1>Edit post</h1>${renderPostForm("/posts/" + ids, "PUT", r.title, r.body, [])}`));
  }

  function update(req, ids) {
    const id = postId(ids);
    const errors = validate(req);
    if (errors.length > 0) {
      return withStatus(422, htmlRes(renderPage("Edit", `<h1>Edit post</h1>${renderPostForm("/posts/" + ids, "PUT", req.form("title"), req.form("body"), errors)}`)));
    }
    const info = updatePost.run(req.form("title"), req.form("body"), id);
    if (info.changes === 0) halt(404, "Post not found");
    touch(id);
    return redirect("/posts/" + ids);
  }

  function destroy(req, ids) {
    const id = postId(ids);
    const info = deletePost.run(id);
    if (info.changes === 0) halt(404, "Post not found");
    touch(id);
    return redirect("/posts");
  }

  function apiIndex(req) {
    const limS = req.query("limit");
    const lim = limS === null ? -1 : parseUint(limS);
    const doc = cached("api:" + lim, ver.list, () => {
      const rows = postsFull.all(lim);
      let s = "[";
      for (let i = 0; i < rows.length; i++) {
        if (i > 0) s += ",";
        const r = rows[i];
        s += JSON.stringify({ id: r.id, title: r.title, body: r.body });
      }
      return s + "]";
    });
    return mkRes(200, "application/json", doc);
  }

  function apiShow(req, ids) {
    const id = parseUint(ids);
    let r;
    if (id >= 0) r = postById.get(id);
    if (r === undefined) haltWith(withStatus(404, mkRes(404, "application/json", JSON.stringify({ error: "not found" }))));
    return mkRes(200, "application/json", JSON.stringify({ id, title: r.title, body: r.body }));
  }

  function apiCreate(req) {
    const errors = validate(req);
    if (errors.length > 0) {
      return withStatus(422, mkRes(422, "application/json", JSON.stringify({ errors })));
    }
    const title = req.form("title");
    const body = req.form("body");
    insertPost.run(title, body);
    const id = lastId.get().id;
    touch(id);
    return created("/api/posts/" + id, mkRes(201, "application/json", JSON.stringify({ id, title, body })));
  }

  function apiStats() {
    const r = statsSql.get();
    return mkRes(200, "application/json", JSON.stringify({ n: r.n, views: r.views, revenue: r.revenue }));
  }

  function apiStatsCol() {
    const vs = toF64View(colByKey.get("v").buf);
    const rs = toF64View(colByKey.get("r").buf);
    const n = vs.length < rs.length ? vs.length : rs.length;
    let views = 0;
    let revenue = 0;
    for (let i = 0; i < n; i++) {
      const v = vs[i];
      views += v;
      revenue += v * rs[i];
    }
    return mkRes(200, "application/json", JSON.stringify({ n, views, revenue }));
  }

  const routeList = [];
  function addRoute(method, pattern, handler) {
    const segs = splitPath(pattern);
    let nparams = 0;
    for (let i = 0; i < segs.length; i++) if (segs[i].charCodeAt(0) === 58) nparams++;
    routeList.push({ method, segs, nparams, handler });
  }
  addRoute("GET", "/", () => redirect("/posts"));
  addRoute("GET", "/health", () => plainRes("ok"));
  addRoute("GET", "/posts", index);
  addRoute("GET", "/posts/new", newPost);
  addRoute("POST", "/posts", create);
  addRoute("GET", "/posts/:id", show);
  addRoute("GET", "/posts/:id/edit", edit);
  addRoute("PUT", "/posts/:id", update);
  addRoute("DELETE", "/posts/:id", destroy);
  addRoute("GET", "/api/posts", apiIndex);
  addRoute("POST", "/api/posts", apiCreate);
  addRoute("GET", "/api/stats", apiStats);
  addRoute("GET", "/api/stats/col", apiStatsCol);
  addRoute("GET", "/api/posts/:id", apiShow);

  function dispatch(req) {
    const segs = splitPath(req.path);
    const meth = req.method === "HEAD" ? "GET" : req.method;
    let allow = "";
    for (let i = 0; i < routeList.length; i++) {
      const rt = routeList[i];
      if (matches(rt.segs, segs)) {
        if (rt.method === meth) {
          try {
            if (rt.nparams === 0) return rt.handler(req);
            if (rt.nparams === 1) return rt.handler(req, paramAt(rt.segs, segs, 0));
            return rt.handler(req, paramAt(rt.segs, segs, 0), paramAt(rt.segs, segs, 1));
          } catch (e) {
            if (e instanceof HaltError) return e.res;
            throw e;
          }
        }
        allow += (allow === "" ? "" : ", ") + rt.method;
      }
    }
    if (allow !== "") return withHeader(withStatus(405, plainRes("405 Method Not Allowed")), "Allow", allow);
    return withStatus(404, plainRes("404 Not Found"));
  }

  function handle(req) {
    // db_sync middleware
    const dv = dataVersion.get().data_version;
    if (dv !== ver.seen) {
      if (ver.seen >= 0) { ver.gen++; ver.list++; }
      ver.seen = dv;
    }
    // method_override middleware
    if (req.method === "POST") {
      const m = req.form("_method");
      if (m !== null) req.method = m.toUpperCase();
    }
    return dispatch(req);
  }

  return { handle, cache };
}

// ----------------------------------------------------------------------------
// 4. Runners: inproc / uncached / serve
// ----------------------------------------------------------------------------

function runLoop(app, n, warmup) {
  const reqs = [
    "GET /posts HTTP/1.1\r\nHost: b\r\n\r\n",
    "GET /api/posts HTTP/1.1\r\nHost: b\r\n\r\n",
    "GET /posts/1 HTTP/1.1\r\nHost: b\r\n\r\n",
    "GET /api/posts/2 HTTP/1.1\r\nHost: b\r\n\r\n",
  ];
  for (let i = 0; i < warmup; i++) {
    const raw = reqs[i & 3];
    const [st, req] = parseRequest(raw, 0);
    if (st !== "ok") throw new Error("parse failed");
    serializeInto(app.handle(req), req.keepAlive, req.method === "HEAD");
  }
  const cacheHitsBefore = app.cache.hits;
  let bytes = 0;
  const t0 = performance.now();
  for (let i = 0; i < n; i++) {
    const raw = reqs[i & 3];
    const [st, req] = parseRequest(raw, 0);
    if (st !== "ok") throw new Error("parse failed");
    const wire = serializeInto(app.handle(req), req.keepAlive, req.method === "HEAD");
    bytes += wire.length;
  }
  const dt = (performance.now() - t0) / 1000;
  const hits = app.cache.hits - cacheHitsBefore;
  return { dt, reqsPerSec: Math.trunc(n / dt), bytes, hits };
}

function parseFlag(args, name, def) {
  const idx = args.indexOf(name);
  if (idx >= 0 && idx + 1 < args.length) return Number(args[idx + 1]);
  return def;
}

const args = process.argv.slice(2);
const cmd = args[0] || "inproc";

if (cmd === "inproc") {
  const sqlite = await loadSqlite();
  const db = sqlite.open(":memory:");
  setupDb(db, 2);
  const app = makeApp(db, { useCache: true });
  const n = args[1] && !args[1].startsWith("--") ? Number(args[1]) : 200000;
  const warmup = parseFlag(args, "--warmup", 0);
  const r = runLoop(app, n, warmup);
  console.log(`${n} requests in ${Math.trunc(r.dt * 1000)} ms: ${r.reqsPerSec} req/s, ${r.bytes} bytes (cache ${r.hits} hits)`);
} else if (cmd === "uncached") {
  const sqlite = await loadSqlite();
  const db = sqlite.open(":memory:");
  setupDb(db, 20);
  const app = makeApp(db, { useCache: false });
  const n = args[1] && !args[1].startsWith("--") ? Number(args[1]) : 40000;
  const warmup = parseFlag(args, "--warmup", 2000);
  const r = runLoop(app, n, warmup);
  console.log(`${n} requests in ${Math.trunc(r.dt * 1000)} ms: ${r.reqsPerSec} req/s, ${r.bytes} bytes`);
} else if (cmd === "serve") {
  const port = args[1] ? Number(args[1]) : 8080;
  const workers = args[2] ? Number(args[2]) : 1;
  const dbPath = args[3] || "/tmp/rails_js_bench.db";
  const sqlite = await loadSqlite();

  if (isBun) {
    if (workers > 1 && !process.env.RAILS_WORKER) {
      const setup = sqlite.open(dbPath);
      setupDb(setup, 2);
      setup.close();
      const children = [];
      for (let i = 0; i < workers; i++) {
        children.push(Bun.spawn([process.execPath, import.meta.path, "serve", String(port), String(workers), dbPath], {
          env: { ...process.env, RAILS_WORKER: "1" },
          stdout: "inherit",
          stderr: "inherit",
        }));
      }
      const stop = () => { for (const c of children) c.kill(); process.exit(0); };
      process.on("SIGTERM", stop);
      process.on("SIGINT", stop);
      console.log(`Bun on Rails: ${workers} workers on http://127.0.0.1:${port} (database ${dbPath})`);
      await Promise.all(children.map((c) => c.exited));
    } else {
      const db = sqlite.open(dbPath);
      setupDb(db, 2);
      const app = makeApp(db, { useCache: true });
      const srv = Bun.serve({
        port,
        hostname: "127.0.0.1",
        reusePort: workers > 1,
        async fetch(httpReq) {
          const url = new URL(httpReq.url);
          const headers = [];
          httpReq.headers.forEach((v, k) => headers.push(k.toLowerCase(), v));
          const body = httpReq.method === "POST" || httpReq.method === "PUT" || httpReq.method === "PATCH"
            ? await httpReq.text()
            : "";
          const qreq = new Request(httpReq.method, url.pathname, url.search.startsWith("?") ? url.search.slice(1) : "", headers, body, true);
          const res = app.handle(qreq);
          const extra = {};
          if (res.extra) {
            for (const line of res.extra.split("\r\n")) {
              const idx = line.indexOf(": ");
              if (idx > 0) extra[line.slice(0, idx)] = line.slice(idx + 2);
            }
          }
          return new Response(httpReq.method === "HEAD" ? null : res.body, {
            status: res.status,
            headers: { "Content-Type": res.ctype, "Server": "Quartz-Rails", ...extra },
          });
        },
      });
      if (!process.env.RAILS_WORKER) {
        console.log(`Bun on Rails: 1 worker on http://127.0.0.1:${srv.port} (database ${dbPath})`);
      }
    }
  } else {
    const http = await import("node:http");
    const cluster = (await import("node:cluster")).default;
    if (workers > 1 && cluster.isPrimary) {
      const setup = sqlite.open(dbPath);
      setupDb(setup, 2);
      setup.close();
      for (let i = 0; i < workers; i++) cluster.fork();
      const stop = () => {
        for (const id in cluster.workers) cluster.workers[id]?.kill();
        process.exit(0);
      };
      process.on("SIGTERM", stop);
      process.on("SIGINT", stop);
      console.log(`Node on Rails: ${workers} workers on http://127.0.0.1:${port} (database ${dbPath})`);
    } else {
      const db = sqlite.open(dbPath);
      setupDb(db, 2);
      const app = makeApp(db, { useCache: true });
      const srv = http.createServer((nreq, nres) => {
        const u = nreq.url || "/";
        const q = u.indexOf("?");
        const path = q < 0 ? u : u.slice(0, q);
        const qs = q < 0 ? "" : u.slice(q + 1);
        const headers = [];
        for (const [k, v] of Object.entries(nreq.headers)) {
          if (v !== undefined) headers.push(k, Array.isArray(v) ? v.join(", ") : v);
        }
        const respond = (body) => {
          const qreq = new Request(nreq.method || "GET", path, qs, headers, body, true);
          const res = app.handle(qreq);
          const outHeaders = { "Content-Type": res.ctype, "Content-Length": Buffer.byteLength(res.body), "Server": "Quartz-Rails" };
          if (res.extra) {
            for (const line of res.extra.split("\r\n")) {
              const idx = line.indexOf(": ");
              if (idx > 0) outHeaders[line.slice(0, idx)] = line.slice(idx + 2);
            }
          }
          nres.writeHead(res.status, outHeaders);
          nres.end(nreq.method === "HEAD" ? undefined : res.body);
        };
        if (nreq.method === "POST" || nreq.method === "PUT" || nreq.method === "PATCH") {
          let body = "";
          nreq.setEncoding("utf8");
          nreq.on("data", (c) => { body += c; });
          nreq.on("end", () => respond(body));
        } else {
          respond("");
        }
      });
      srv.listen(port, "127.0.0.1", () => {
        if (workers === 1) {
          console.log(`Node on Rails: 1 worker on http://127.0.0.1:${port} (database ${dbPath})`);
        }
      });
    }
  }
} else {
  console.error("Usage: rails_bench.mjs [inproc|uncached|serve] ...");
  process.exit(1);
}
