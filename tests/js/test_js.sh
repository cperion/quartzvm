#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

trap 'rm -f /tmp/test_js_*' EXIT

PASS=0
FAIL=0

fail() {
  echo "FAIL: $1"
  FAIL=$((FAIL + 1))
}

pass() {
  PASS=$((PASS + 1))
}

echo "=== 1. Check JS library files ==="
./quartz check lib/js_rt.qz && pass || fail "check lib/js_rt.qz"
./quartz check lib/js.qz && pass || fail "check lib/js.qz"
./quartz check examples/js_run.qz && pass || fail "check examples/js_run.qz"

echo "=== 2. AST-PE Folding & Residual Code Inspection ==="
cat > /tmp/test_js_pe.qz <<'EOF'
import lib.js_rt
import lib.js

fun assert_eq(name, got, want) =
  if got != want then
    @.error ("ASSERT FAILED [" .. name .. "]: got=" .. str got .. " want=" .. str want)
  end
end

fun assert_contains(name, hay, needle) =
  if hay:find needle < 0 then
    @.error ("ASSERT CONTAINS FAILED [" .. name .. "]: missing '" .. needle .. "' in:\n" .. hay)
  end
end

fun assert_not_contains(name, hay, needle) =
  if hay:find needle >= 0 then
    @.error ("ASSERT NOT CONTAINS FAILED [" .. name .. "]: unexpected '" .. needle .. "' in:\n" .. hay)
  end
end

-- 2a. Constant arithmetic, bitwise, **, template strings, Math.sqrt, typeof
let r1 = js.emit([[
  const a = (2 + 3) * 4;
  const b = (2 ** 10) | 0;
  const c = (-1) >>> 0;
  const d = `val=${a}:${Math.sqrt(16)}:${typeof null}:${typeof undefined}`;
  d;
]], [ pe = true ])
assert_contains("pe_const_str", r1.code, "\"val=20:4.0:object:undefined\"")
assert_eq("pe_const_eval", js.eval([[
  const a = (2 + 3) * 4;
  const b = (2 ** 10) | 0;
  const c = (-1) >>> 0;
  `${a}|${b}|${c}|${Math.sqrt(16)}|${typeof null}|${typeof undefined}`;
]], nil), "20|1024|4294967295.0|4.0|object|undefined")

-- 2b. Dead branch elimination
let r2 = js.emit([[
  const DEBUG = false;
  let out = 1;
  if (DEBUG) {
    out = 999;
    console.log("DEAD_MARKER");
  } else {
    out = 77;
  }
  out;
]], [ pe = true ])
assert_not_contains("dead_branch_eliminated", r2.code, "DEAD_MARKER")
assert_not_contains("dead_branch_no_if", r2.code, "if ")
assert_contains("dead_branch_folded_val", r2.code, "77")
assert_eq("dead_branch_eval", js.eval([[
  const DEBUG = false;
  let out = 1;
  if (DEBUG) out = 999; else out = 77;
  out;
]], nil), 77)

-- 2c. Virtual object projection inside residual function (no table allocation!)
let r3 = js.emit([[
  function f(x) {
    const o = { a: x, b: 42 };
    return o.b;
  }
  f(JSON.parse("9"));
]], [ pe = true ])
assert_contains("virtual_obj_return_42", r3.code, "return 42")
assert_not_contains("virtual_obj_no_alloc", r3.code, "a = ")
assert_eq("virtual_obj_eval", js.eval([[
  function f(x) { const o = { a: x, b: 42 }; return o.b; }
  f(JSON.parse("9"));
]], nil), 42)
assert_eq("pe_call_folded_last_expr", js.eval([[
  function f(x) { const o = { a: x, b: 42 }; return o.b; }
  f(9);
]], nil), 42)

-- 2d. Bounded pure loop folding (no `for` in residual!)
let r4 = js.emit([[
  let s = 0;
  for (let i = 0; i < 10; i++) s += i;
  s;
]], [ pe = true ])
assert_not_contains("pe_loop_no_for", r4.code, "for ")
assert_contains("pe_loop_val", r4.code, "45")
assert_eq("pe_loop_eval", js.eval([[
  let s = 0;
  for (let i = 0; i < 10; i++) s += i;
  s;
]], nil), 45)

-- 2e. Pure known function call folding
let r5 = js.emit([[
  function sq(n) { return n * n; }
  const y = sq(7) + 1;
  y;
]], [ pe = true ])
assert_not_contains("pe_call_folded_no_fn", r5.code, "fun ")
assert_contains("pe_call_val", r5.code, "50")
assert_eq("pe_call_eval", js.eval([[
  function sq(n) { return n * n; }
  sq(7) + 1;
]], nil), 50)

-- 2f. Loop-local virtual object + pure call + discard step + bound hoist inside residual loop
let r6 = js.emit([[
  const DEBUG = false;
  const FACTOR = 3;
  function weight(k) { return k * k + 1; }
  function run(n) {
    let acc = 0;
    for (let i = 0; i < n; i++) {
      const cfg = { tag: i, bias: 7 };
      if (DEBUG) console.log(i);
      acc += cfg.bias + FACTOR * 2 + weight(4);
    }
    return acc;
  }
  run(JSON.parse("100"));
]], [ pe = true ])
assert_not_contains("loop_local_no_table", r6.code, "tag = ")
assert_not_contains("loop_local_no_weight", r6.code, "_weight")
assert_not_contains("loop_local_no_pre", r6.code, "_pre")
assert_contains("loop_local_folded_add", r6.code, "+ 30")
assert_eq("loop_local_eval", js.eval([[
  const DEBUG = false;
  const FACTOR = 3;
  function weight(k) { return k * k + 1; }
  function run(n) {
    let acc = 0;
    for (let i = 0; i < n; i++) {
      const cfg = { tag: i, bias: 7 };
      if (DEBUG) console.log(i);
      acc += cfg.bias + FACTOR * 2 + weight(4);
    }
    return acc;
  }
  run(JSON.parse("100"));
]], nil), 3000)

print "pe_ok"
EOF
OUT=$(./quartz /tmp/test_js_pe.qz)
[ "$OUT" = "pe_ok" ] && pass || fail "AST-PE folding output=$OUT"

echo "=== 3. Mutation & Join Soundness ==="
cat > /tmp/test_js_mut.qz <<'EOF'
import lib.js_rt
import lib.js

fun assert_eq(name, got, want) =
  if got != want then
    @.error ("ASSERT FAILED [" .. name .. "]: got=" .. str got .. " want=" .. str want)
  end
end

-- Outer let mutated in residual if/else (two-sided & one-sided)
assert_eq("mut_if_both", js.eval([[
  function test(c) {
    let x = 10;
    if (c) { x = 20; } else { x = 30; }
    return x;
  }
  test(true) * 100 + test(false);
]], nil), 2030)

assert_eq("mut_if_onesided", js.eval([[
  function test(c) {
    let x = 10;
    if (c) { x += 5; }
    return x;
  }
  test(true) * 100 + test(false);
]], nil), 1510)

-- Outer let mutated in for / while / do..while / for..of
assert_eq("mut_loops", js.eval([[
  function sumLoops(n) {
    let acc = 0;
    for (let i = 1; i <= n; i++) acc += i;
    let j = 0;
    while (j < n) { acc += j; j++; }
    let k = 0;
    do { acc += 1; k++; } while (k < 2);
    const xs = [1, 2, 3];
    for (const v of xs) acc += v;
    return acc;
  }
  sumLoops(4);
]], nil), 24)

-- Virtual object demoted & mutated in residual branch / loop
assert_eq("mut_virtual_obj_branch", js.eval([[
  function test(flag) {
    const o = { a: 1, b: 10 };
    if (flag) { o.b = 99; }
    return o.a + o.b;
  }
  test(true) * 1000 + test(false);
]], nil), 100011)

assert_eq("mut_virtual_obj_loop", js.eval([[
  function test(n) {
    const box = { v: 1 };
    for (let i = 0; i < n; i++) { box.v += 2; }
    return box.v;
  }
  test(5);
]], nil), 11)

-- Loop-local virtual object capturing outer loop var before mutation (`demote_v_using_var`)
assert_eq("mut_loop_local_capture", js.eval([[
  function test(n) {
    const out = [];
    for (let i = 0; i < n; i++) {
      const o = { a: i, b: 7 };
      i += 1;
      out.push(o.a);
    }
    return out.join(",");
  }
  test(6);
]], nil), "0,2,4")

-- Loop-local virtual object conditionally mutated inside inner branch
assert_eq("mut_loop_local_branch", js.eval([[
  function test(n) {
    let acc = 0;
    for (let i = 0; i < n; i++) {
      const o = { a: 1, b: 7 };
      if (i % 2 === 0) o.b = 10;
      acc += o.b;
    }
    return acc;
  }
  test(5);
]], nil), 44)

-- Large loop > PE step budget stops PE cleanly and runs residually
assert_eq("large_loop_budget", js.eval([[
  let s = 0;
  for (let i = 0; i < 3000; i++) s += 1;
  s;
]], nil), 3000)

print "mut_ok"
EOF
OUT=$(./quartz /tmp/test_js_mut.qz)
[ "$OUT" = "mut_ok" ] && pass || fail "Mutation & join soundness output=$OUT"

echo "=== 4. JavaScript Semantics ==="
cat > /tmp/test_js_sem.qz <<'EOF'
import lib.js_rt
import lib.js

fun assert_eq(name, got, want) =
  if got != want then
    @.error ("ASSERT FAILED [" .. name .. "]: got=" .. str got .. " want=" .. str want)
  end
end

let sem_js = [[
  function runAll() {
    const out = [];

    // null vs undefined & strict equality
    out.push(typeof null);
    out.push(typeof undefined);
    out.push(null == undefined ? 1 : 0);
    out.push(null === undefined ? 1 : 0);
    out.push(null !== undefined ? 1 : 0);
    out.push(5 == "5" ? 1 : 0);
    out.push(5 === "5" ? 1 : 0);

    // truthiness: 0, "", NaN, null, undefined, false falsy; [], {}, "0", 1 truthy
    function t(v) { return v ? 1 : 0; }
    out.push("" + t(0) + t("") + t(NaN) + t(null) + t(undefined) + t(false) + t([]) + t({}) + t("0") + t(1));

    // polymorphic +, bitops, **, ??, &&, ||, ?:
    out.push(10 + 5);
    out.push("a" + 5);
    out.push(5 + "b");
    out.push(2 ** 8);
    out.push((0xffffffff | 0));
    out.push((-1) >>> 0);
    out.push(null ?? 42);
    out.push(0 ?? 42);
    out.push(0 || "fallback");
    out.push(7 && 9);

    // pre/post ++/-- & compound assignments
    let c = 5;
    const p1 = c++;
    const p2 = ++c;
    const p3 = c--;
    const p4 = --c;
    c += 10; c -= 3; c *= 2; c %= 19; c |= 8; c &= 15; c ^= 3;
    out.push(`${p1},${p2},${p3},${p4},${c}`);

    // closures capturing mutable outer let, arrows, defaults, rest
    function makeCounter(start = 10) {
      let cur = start;
      return (step = 1, ...extra) => {
        cur += step;
        for (const e of extra) cur += e;
        return cur;
      };
    }
    const cnt = makeCounter();
    out.push(cnt());
    out.push(cnt(5, 2, 3));

    // hoisted mutual recursion + block-scoped let shadowing
    out.push(isEven(8) ? 1 : 0);
    out.push(isOdd(7) ? 1 : 0);
    function isEven(n) { return n === 0 ? true : isOdd(n - 1); }
    function isOdd(n) { return n === 0 ? false : isEven(n - 1); }

    let sh = 1;
    {
      let sh = 99;
      out.push(sh);
    }
    out.push(sh);

    // class + inheritance + super + this
    class Animal {
      constructor(name) { this.name = name; }
      speak() { return this.name; }
    }
    class Dog extends Animal {
      constructor(name, bark) {
        super(name);
        this.bark = bark;
      }
      speak() { return super.speak() + ":" + this.bark; }
    }
    const rex = new Dog("Rex", "woof");
    out.push(rex.speak());

    // Typed & any-typed Array methods
    const arr = [1, 2, 3, 4];
    arr.push(5);
    const popped = arr.pop();
    const mapped = arr.map(x => x * 2).filter(x => x > 2);
    const sum = mapped.reduce((a, b) => a + b, 0);
    out.push(`${popped}|${arr.length}|${mapped.join("-")}|${sum}|${arr.indexOf(3)}|${arr.includes(9)}`);
    function anyArrOps(xs) {
      xs.push(6);
      return xs.map(x => x + 1).slice(1, 3).join(",");
    }
    out.push(anyArrOps([10, 20]));

    // Typed & any-typed String methods
    const s = "  Hello Quartz  ";
    out.push(`${s.trim().toLowerCase()}|${"abc".toUpperCase()}|${"hello".startsWith("he")}|${"hello".endsWith("lo")}`);
    out.push(`${"abcdef".slice(1, 4)}|${"a,b,c".split(",").join(";")}|${"ha".repeat(3)}|${"foo bar".replace("bar", "baz")}`);
    function anyStrOps(v) {
      return `${v.length}|${v.trim().toUpperCase()}|${v.indexOf("Q")}`;
    }
    out.push(anyStrOps(" Qi "));

    // Object, Math, JSON
    const obj = Object.assign({ a: 1 }, { b: 2 });
    out.push(Object.keys(obj).length + ":" + Object.values(obj).reduce((a, b) => a + b, 0));
    out.push(JSON.stringify(JSON.parse('{"k":123}')));
    out.push(Math.max(3, 9, 4) + ":" + Math.min(3, 9, 4));

    // break/continue across for/while/do..while/for..of & return inside scoped loop
    let lp = 0;
    for (let i = 0; i < 10; i++) {
      if (i % 2 === 0) continue;
      if (i > 7) break;
      lp += i;
    }
    let dw = 0;
    let di = 0;
    do {
      di++;
      if (di === 2) continue;
      if (di === 5) break;
      dw += di;
    } while (di < 10);
    let fo = 0;
    for (const v of [10, 20, 30, 40]) {
      if (v === 20) continue;
      if (v === 40) break;
      fo += v;
    }
    out.push(`${lp}|${dw}|${fo}`);

    function retInLoop(target) {
      for (let i = 0; i < 10; i++) {
        if (i === 1) continue;
        if (i === target) return i * 10;
        if (i === 8) break;
      }
      return -1;
    }
    out.push(`${retInLoop(4)}|${retInLoop(9)}`);

    // switch with break, fallthrough, default, return
    function swTest(v) {
      let r = "";
      switch (v) {
        case 1: r += "one";
        case 2: r += "two"; break;
        case 3: return "three";
        default: r += "def";
      }
      return r;
    }
    out.push(`${swTest(1)}|${swTest(2)}|${swTest(3)}|${swTest(9)}`);

    // try / catch / finally / throw & return inside try
    let tr = "";
    try {
      tr += "t1:";
      throw "boom";
    } catch (e) {
      tr += e + ":";
    } finally {
      tr += "f1";
    }
    function tryRet() {
      try {
        return 123;
      } finally {
        tr += ":f2";
      }
    }
    const rv = tryRet();
    let nested = "";
    try {
      try {
        throw "inner";
      } finally {
        nested += "fin:";
      }
    } catch (e) {
      nested += e;
    }
    out.push(`${tr}|${rv}|${nested}`);

    // Optional TS type annotations
    function addTS(a: number, b: number): number {
      return a + b;
    }
    out.push(addTS(14, 28));

    return out.join(" ## ");
  }
  runAll();
]]

let res_pe = js.eval(sem_js, [ pe = true ])
let res_nope = js.eval(sem_js, [ pe = false ])
assert_eq("pe_vs_nope_parity", res_pe, res_nope)

let expected = "object ## undefined ## 1 ## 0 ## 1 ## 1 ## 0 ## 0000001111 ## 15 ## a5 ## 5b ## 256 ## -1 ## 4294967295.0 ## 42 ## 0 ## fallback ## 9 ## 5,7,7,5,14 ## 11 ## 21 ## 1 ## 1 ## 99 ## 1 ## Rex:woof ## 5|4|4-6-8|18|2|false ## 21,7 ## hello quartz|ABC|true|true ## bcd|a;b;c|hahaha|foo baz ## 4|QI|1 ## 2:3 ## {\"k\":123} ## 9:3 ## 16|8|40 ## 40|-1 ## onetwo|two|three|def ## t1:boom:f1:f2|123|fin:inner ## 42"
assert_eq("semantics_exact", res_pe, expected)

print "sem_ok"
EOF
OUT=$(./quartz /tmp/test_js_sem.qz)
[ "$OUT" = "sem_ok" ] && pass || fail "JS semantics output=$OUT"

echo "=== 5. CLI Runner (examples/js_run.qz) ==="
cat > /tmp/test_js_cli.js <<'EOF'
const factor = 6;
function calc(x) { return x * factor + 1; }
console.log(calc(7));
EOF
OUT=$(./quartz examples/js_run.qz /tmp/test_js_cli.js)
[ "$OUT" = "43" ] && pass || fail "js_run.qz <file.js> output=$OUT"
OUT_NP=$(./quartz examples/js_run.qz --no-pe /tmp/test_js_cli.js)
[ "$OUT_NP" = "43" ] && pass || fail "js_run.qz --no-pe output=$OUT_NP"
EMIT_OUT=$(./quartz examples/js_run.qz --emit /tmp/test_js_cli.js)
echo "$EMIT_OUT" | grep -q "console.log(43)" && pass || fail "js_run.qz --emit missing folded console.log(43)"

echo "=== 6. End-to-End SBBV AOT (.qbin) ==="
cat > /tmp/test_js_aot_src.js <<'EOF'
const SCALE = 3;
class Vec2 {
  constructor(x, y) {
    this.x = x;
    this.y = y;
  }
  norm2() {
    return this.x * this.x + this.y * this.y;
  }
}
function run(n) {
  let acc = 0;
  for (let i = 1; i <= n; i++) {
    const v = new Vec2(i, SCALE);
    acc += Math.floor(Math.sqrt(v.norm2()));
  }
  return acc;
}
console.log("aot:" + run(10));
EOF
./quartz examples/js_run.qz --standalone /tmp/test_js_aot_src.js -o /tmp/test_js_aot.qz >/dev/null
./quartz aot /tmp/test_js_aot.qz -o /tmp/test_js_aot.qbin >/dev/null
AOT_OUT=$(./quartz /tmp/test_js_aot.qbin)
[ "$AOT_OUT" = "aot:60" ] && pass || fail "SBBV AOT output='$AOT_OUT' (expected 'aot:60')"

echo "=== Summary: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" -eq 0 ]
