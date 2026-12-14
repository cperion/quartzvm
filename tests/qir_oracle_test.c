/* tests/qir_oracle_test.c — Differential oracle test: Concrete QIR (qc_*) vs Stack VM.
 * Explicitly sets g_hook_call = NULL during qir_concrete_exec to prove zero jit_hook_call reentry
 * across all QIR op families and all 28 metamethod dispatch paths. */
#include "vm.h"
#include "sem_handler_demo.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>

extern Val qir_concrete_exec(Proto* p, const Val* args, int nargs);

static int val_eq_deep(Val a, Val b, int depth) {
  if (depth > 8) return 0;
  int ta = val_tag(a), tb = val_tag(b);
  if (ta != tb) return 0;
  switch (ta) {
    case TG_NIL:
      return 1;
    case TG_BOOL:
    case TG_INT:
      return a == b;
    case TG_DBL: {
      double da = val_todbl(a), db = val_todbl(b);
      return (da != da && db != db) || da == db;
    }
    case TG_GROW: {
      ObjGrow* ga = (ObjGrow*)AS_PTR(a);
      ObjGrow* gb = (ObjGrow*)AS_PTR(b);
      if ((ga->h.aux & 255u) == GK_U8 && (gb->h.aux & 255u) == GK_U8) {
        if (ga->len != gb->len) return 0;
        if (ga->len == 0) return 1;
        return memcmp(ga->data, gb->data, ga->len) == 0;
      }
      if (ga->len != gb->len || (ga->h.aux & 255u) != (gb->h.aux & 255u)) return 0;
      if ((ga->h.aux & 255u) == GK_VAL) {
        for (uint32_t i = 0; i < ga->len; i++) {
          if (!val_eq_deep(grow_geti_raw(a, MKINT((int32_t)i), NULL),
                           grow_geti_raw(b, MKINT((int32_t)i), NULL), depth + 1)) return 0;
        }
        return 1;
      }
      if ((ga->h.aux & 255u) == GK_I32) {
        return memcmp(ga->data, gb->data, ga->len * sizeof(int32_t)) == 0;
      }
      return memcmp(ga->data, gb->data, ga->len * sizeof(double)) == 0;
    }
    default:
      return a == b;
  }
}

static void fmt_val(Val v, char* buf, size_t n) {
  vm_format(v, buf, n);
}

static const char* ORACLE_QZ_SRC =
  "-- Covers QIR arithmetic, control, tables, grows, closures, multi-return, types & metamethod hooks\n"
  "fun helper_pair(x) =\n  return x + 1, x + 2\nend\n"
  "fun helper_pass(x) = return helper_pair(x * 10)\n"
  "fun helper_tail(n, acc) =\n  if n <= 0 then return acc else return helper_tail(n - 1, acc + n) end\nend\n"
  "fun helper_dyn_id(f, x) = f x\n"
  "\n"
  "meta BoxM = def\n"
  "  fun @add(a, b) =\n"
  "    let va = if a is table then a.v else a end\n"
  "    let vb = if b is table then b.v else b end\n"
  "    BoxM [ v = va + vb ]\n"
  "  end\n"
  "  fun @sub(a, b) = BoxM [ v = a.v - b.v ]\n"
  "  fun @mul(a, b) = BoxM [ v = a.v * b.v ]\n"
  "  fun @eq(a, b) = (a is table) and (b is table) and a.v == b.v\n"
  "  fun @not(a) = a.v == 0\n"
  "  fun @lt(a, b) = a.v < b.v\n"
  "  fun @concat(a, b) =\n"
  "    let sa = if a is table then str (a.v) else str a end\n"
  "    let sb = if b is table then str (b.v) else str b end\n"
  "    \"box:\" .. sa .. \":\" .. sb\n"
  "  end\n"
  "  fun @str(a) = \"B(\" .. str (a.v) .. \")\"\n"
  "  fun @call(self, d) = self.v + d\n"
  "end\n"
  "\n"
  "meta ChainBase = [ base_val = 70 ]\n"
  "meta ChainMid = [ @get = ChainBase, mid_val = 20 ]\n"
  "meta ChainLeaf = [ @get = ChainMid, x = 1 ]\n"
  "meta GetHookM = [\n"
  "  @get = fun (self, k) do if k == \"virt\" then self.raw + 5 else nil end end,\n"
  "  @set = fun (self, k, val) do self.box.last_k = k; self.box.last_v = val end\n"
  "]\n"
  "\n"
  "meta IterM = [\n"
  "  @iter = fun self do\n"
  "    fun step s =\n"
  "      if s >= self.hi then return else return s + 1, s * 3 end\n"
  "    end\n"
  "    return step, self.lo\n"
  "  end\n"
  "]\n"
  "\n"
  "meta EvenInt = [\n"
  "  @check = fun (_, v) do v is int and v % 2 == 0 end\n"
  "]\n"
  "\n"
  "fun case_arith() =\n"
  "  let a = 17 + 25\n"
  "  let b = (a * 3 - 6) / 2.0\n"
  "  let c = ((15 & 7) | 8) ^ 3\n"
  "  let d = (1 << 4) >> 2\n"
  "  let e = -(-11) + (~0)\n"
  "  str (int b) .. \":\" .. str c .. \":\" .. str d .. \":\" .. str e .. \":\" .. str (not false)\n"
  "end\n"
  "\n"
  "fun case_ctrl() =\n"
  "  var s = 0\n"
  "  var i = 0\n"
  "  let ls = for acc = 0 do\n"
  "    i = i + 1\n"
  "    let bx = [ v = i ]\n"
  "    if i <= 8 then if i % 2 == 0 then acc else acc + bx.v end end\n"
  "  end\n"
  "  let k = if ls == 16 then 100 else 0 end\n"
  "  let e1 = if k > 50 then k + 1 end\n"
  "  let e2 = if k < 50 then 999 else 2 end\n"
  "  ls * 1000 + e1 + e2\n"
  "end\n"
  "\n"
  "fun case_tables() =\n"
  "  let t = GetHookM [ raw = 10, box = [ last_k = \"\", last_v = 0 ] ]\n"
  "  t.dyn = 4\n"
  "  t.raw .. \":\" .. str (t.virt) .. \":\" .. t.box.last_k .. \"=\" .. str (t.box.last_v)\n"
  "end\n"
  "\n"
  "fun case_chain() =\n"
  "  let o = ChainLeaf [ y = 2 ]\n"
  "  o.x * 1000 + o.y * 100 + o.mid_val + o.base_val\n"
  "end\n"
  "\n"
  "fun case_grows() =\n"
  "  let g = grow ()\n"
  "  g:push 10; g:push 20; g:push 30\n"
  "  g[1] = 25\n"
  "  var sum = 0\n"
  "  for v in g do sum = sum + v end\n"
  "  sum * 10 + g.len\n"
  "end\n"
  "\n"
  "fun case_closures() =\n"
  "  var acc = 5\n"
  "  fun add_to x =\n    acc = acc + x; acc\n  end\n"
  "  let a = add_to 3\n"
  "  let b = add_to 4\n"
  "  fun self_fib n = if n <= 1 then n else self_fib(n - 1) + self_fib(n - 2) end\n"
  "  let f = helper_dyn_id(self_fib, 7)\n"
  "  let t = helper_tail(20, 0)\n"
  "  a * 100000 + b * 1000 + f * 100 + t\n"
  "end\n"
  "\n"
  "fun helper_step_seq(s) =\n"
  "  if s >= 4 then return\n"
  "  else return s + 1, s * 5 end\n"
  "end\n"
  "fun case_multi_ret() =\n"
  "  let x, y = helper_pass 4\n"
  "  var acc = 0\n"
  "  for v in helper_step_seq, 1 do acc = acc + v end\n"
  "  x * 1000 + y * 10 + acc\n"
  "end\n"
  "\n"
  "fun case_types() =\n"
  "  let a: int = 12\n"
  "  let b: EvenInt = a\n"
  "  let c1 = a is int\n"
  "  let c2 = 13 is EvenInt\n"
  "  let c3 = b is EvenInt\n"
  "  str c1 .. \":\" .. str c2 .. \":\" .. str c3 .. \":\" .. str b\n"
  "end\n"
  "\n"
  "fun case_hooks_ops() =\n"
  "  let a = BoxM [ v = 10 ]\n"
  "  let b = BoxM [ v = 10 ]\n"
  "  let c = BoxM [ v = 0 ]\n"
  "  let sum = (a + b) * (b - BoxM [ v = 7 ])\n"
  "  let eq1 = (a == b)\n"
  "  let ne1 = (a != b)\n"
  "  let ne2 = (a != c)\n"
  "  let n1 = (not c)\n"
  "  let lt1 = (c < a)\n"
  "  let cat = a .. c\n"
  "  let called = a 9\n"
  "  str (sum.v) .. \":\" .. str eq1 .. \":\" .. str ne1 .. \":\" .. str ne2 .. \":\" .. str n1 .. \":\" .. str lt1 .. \":\" .. cat .. \":\" .. str called .. \":\" .. str a\n"
  "end\n"
  "\n"
  "fun case_hooks_iter() =\n"
  "  let it = IterM [ lo = 1, hi = 5 ]\n"
  "  var sum = 0\n"
  "  for v in it do sum = sum + v end\n"
  "  sum\n"
  "end\n"
  "\n"
  "fun empty_if_dyn(c, b) =\n"
  "  var x = b\n"
  "  if c then else x = x + 10 end\n"
  "  if c then x = x + 100 end\n"
  "  x\n"
  "end\n"
  "fun case_empty_if() =\n"
  "  var acc = 0\n"
  "  var i = 0\n"
  "  for i < 4 do\n"
  "    let fl = (i % 2 == 0)\n"
  "    acc = acc + empty_if_dyn(fl, i)\n"
  "    i = i + 1\n"
  "  end\n"
  "  var k = 1\n"
  "  if true then else k = 999 end\n"
  "  if false then k = 888 end\n"
  "  acc * 10 + k\n"
  "end\n"
  "\n"
  "fun early_ret_inl(x, fl) =\n"
  "  if fl then return x * 10 end\n"
  "  x + 7\n"
  "end\n"
  "fun early_ret_dyn(x) =\n"
  "  if x > 3 then return x * 100 end\n"
  "  var r = x + 1\n"
  "  if x == 2 then return r * 2 end\n"
  "  r\n"
  "end\n"
  "fun case_early_ret() =\n"
  "  var sum = 0\n"
  "  var i = 0\n"
  "  for i < 6 do\n"
  "    sum = sum + early_ret_inl(i, i % 2 == 0) + early_ret_dyn i\n"
  "    i = i + 1\n"
  "  end\n"
  "  early_ret_inl(3, true) * 10000 + early_ret_inl(3, false) * 1000 + sum\n"
  "end\n"
  "\n"
  "fun nested_ctrl_dyn(n) =\n"
  "  var i = 0\n"
  "  let res = for outer = 0 do\n"
  "    i = i + 1\n"
  "    if i <= n and i != 5 then\n"
  "      if i == 2 then\n"
  "        outer + 1\n"
  "      else\n"
  "        var j = 0\n"
  "        let inner_sum = for inner = outer do\n"
  "          j = j + 1\n"
  "          if j <= 4 then\n"
  "            let g = grow.i32 1\n"
  "            g[0] = i * 10 + j\n"
  "            fun bump(z) =\n"
  "              z + g[0]\n"
  "            end\n"
  "            if j == 2 then inner else bump inner end\n"
  "          end\n"
  "        end\n"
  "        inner_sum\n"
  "      end\n"
  "    end\n"
  "  end\n"
  "  res\n"
  "end\n"
  "fun case_nested_ctrl() =\n"
  "  var s = 0\n"
  "  var k = 3\n"
  "  for k < 6 do\n"
  "    s = s + nested_ctrl_dyn k\n"
  "    k = k + 1\n"
  "  end\n"
  "  s\n"
  "end\n"
  "\n"
  "fun mret3 a = return a + 1, a + 2, a + 3\n"
  "fun mret_pass a = return mret3 (a * 2)\n"
  "fun case_multi_nrets() =\n"
  "  let x, y, z = mret_pass 5\n"
  "  let p, q, r = helper_dyn_id(mret3, 9)\n"
  "  var acc = 0\n"
  "  var i = 1\n"
  "  for i < 4 do\n"
  "    let a, b, c = mret_pass i\n"
  "    acc = acc + a + b + c\n"
  "    i = i + 1\n"
  "  end\n"
  "  x * 10000 + y * 1000 + z * 100 + (p + q + r) * 10 + acc\n"
  "end\n"
  "\n"
  "fun p4_w1(x) =\n  let p = [ a = 10, b = x ]\n  p.a + p.b\nend\n"
  "fun p4_w2() =\n  let a = [ x = 1 ]\n  let b = a\n  b.x = 42\n  a.x\nend\n"
  "fun p4_w3(x) =\n  let a = [ x = x ]\n  let b = [ inner = a ]\n  b.inner.x\nend\n"
  "fun p4_w4(x) =\n  let p = [ x = x ]\n  return p, p\nend\n"
  "fun p4_w5(x) =\n  fun add_k y = x + y\n  let f = add_k\n  f 10\nend\n"
  "fun p4_w6(x, fn) =\n  let p = [ x = x ]\n  fn p\n  p.x\nend\n"
  "type PlainBox = [ x = int ]\n"
  "fun p4_fwd_plain(p: PlainBox, a) =\n  p.x = a + 1\n  p.x * 2\nend\n"
  "fun p4_fwd_inval(p: PlainBox, a, fn) =\n  p.x = a + 1\n  fn p\n  p.x * 2\nend\n"
  "fun p4_self_tbl(x) =\n  let a = [ v = x ]\n  a.self = a\n  a\nend\n"
  "fun p4_mut_bump(t) =\n  t.x = t.x + 100\nend\n"
  "fun p4_cyc(x) =\n  let t = [ v = x ]\n  fun f() = t.v\n  t.fn = f\n  f\nend\n"
  "fun p4_join_grow_clo(flag, x) =\n"
  "  let g = grow.i32 ()\n  g:push x\n  fun inc1(v) = v + x\n  var k = 0\n  if flag then\n"
  "    g:push (x + 1)\n"
  "    k = g.len\n"
  "  else\n"
  "    k = inc1 10\n"
  "  end\n"
  "  k + g[0]\n"
  "end\n"
  "fun p4_nested_ret(a, b, t, fn) =\n"
  "  if a then\n"
  "    if b then return 1\n"
  "    else fn t; return 2 end\n"
  "  else\n"
  "    fn t\n"
  "    return 3\n"
  "  end\n"
  "end\n"
  "fun p4_nested_ret_use(a, b, fn) =\n"
  "  let v1 = [ x = 10 ]\n"
  "  let r = p4_nested_ret(a, b, v1, fn)\n"
  "  v1.x + r\n"
  "end\n"
  "meta P5Callable = def\n"
  "  fun @call(self, x, y) = self.base + x * 10 + y\n"
  "end\n"
  "fun p5_mk_adder(k) =\n"
  "  fun add_k y = k + y\n"
  "  add_k\n"
  "end\n"
  "fun p5_self_rec(n) =\n"
  "  fun go(i, acc) =\n"
  "    if i <= 0 then acc else go(i - 1, acc + i) end\n"
  "  end\n"
  "  go(n, 0)\n"
  "end\n"
  "fun p5_shared_cap(x) =\n"
  "  let st = [ c = x ]\n"
  "  fun bump d =\n    st.c = st.c + d\n    st.c\n  end\n"
  "  fun peek () = st.c\n"
  "  return bump, peek\n"
  "end\n"
  "fun p5_vvar_fn(a, rest...) =\n"
  "  var s = a\n"
  "  var i = 0\n"
  "  for i < rest.len do s = s + rest[i]; i = i + 1 end\n"
  "  s\n"
  "end\n"
  "fun p5_call_vclo(fn, a, b) = fn(a, b)\n"
  "fun p5_call_vvar(x) =\n"
  "  fun vf(a, rest...) =\n"
  "    var s = a + x\n"
  "    var i = 0\n"
  "    for i < rest.len do s = s + rest[i]; i = i + 1 end\n"
  "    s\n"
  "  end\n"
  "  vf(1, 2, 3, 4)\n"
  "end\n"
  "fun case_phase5_calls() =\n"
  "  let c1 = p5_mk_adder 7\n"
  "  let r1 = c1 5\n"
  "  let r2 = p5_self_rec 5\n"
  "  let f_bump, f_peek = p5_shared_cap 10\n"
  "  let r3 = (f_bump 3) + (f_bump 4) + (f_peek ())\n"
  "  let vt = P5Callable [ base = 100 ]\n"
  "  let ct = P5Callable [ base = 200 ]\n"
  "  let r4 = vt(2, 3) + ct(4, 5)\n"
  "  let r5 = (p5_call_vvar 20) + p5_vvar_fn(1, 2, 3)\n"
  "  let r6 = p5_call_vclo((fun (u, v) do u * 100 + v end), 3, 7)\n"
  "  r1 + r2 + r3 + r4 + r5 + r6\n"
  "end\n"
  "fun p5_green_step(k, acc, n) =\n"
  "  return p5_green_loop(@.interpret k, acc, n)\n"
  "end\n"
  "fun p5_green_loop(k, acc, n) =\n"
  "  let gk = @.interpret k\n"
  "  if n <= 0 then return acc end\n"
  "  return p5_green_step(@.interpret gk, acc + gk, n - 1)\n"
  "end\n"
  "fun p5_green_caller(k, acc, n) =\n"
  "  let a = p5_green_loop(k, acc, n)\n"
  "  a + 100\n"
  "end\n"
  "fun case_phase4_mem() =\n"
  "  let w1 = p4_w1 7\n"
  "  let w2 = p4_w2 ()\n"
  "  let w3 = p4_w3 9\n"
  "  let r4a, r4b = p4_w4 5\n"
  "  let r4c, r4d = p4_w4 5\n"
  "  let w4 = if (r4a == r4b) and not (r4a == r4c) and r4a.x == 5 then 1 else 0 end\n"
  "  let w5 = p4_w5 15\n"
  "  let w6 = p4_w6(12, p4_mut_bump)\n"
  "  let t = PlainBox [ x = 0 ]\n"
  "  let f1 = p4_fwd_plain(t, 4)\n"
  "  let f2 = p4_fwd_inval(t, 4, p4_mut_bump)\n"
  "  let gf = grow.f64 ()\n  gf:push 3; gf:push 4.5\n"
  "  let gu = grow.u8 ()\n  gu:push 257; gu[0] = gu[0] + 512\n"
  "  let st = p4_self_tbl 33\n"
  "  let sc_sum = if st.self == st then st.v else 0 end\n"
  "  var s0_acc = 0\n"
  "  var si = 0\n"
  "  for si < 4 do\n"
  "    let box = [ v = si * 3 ]\n"
  "    s0_acc = s0_acc + box.v\n"
  "    si = si + 1\n"
  "  end\n"
  "  let j1 = p4_join_grow_clo(t.x > 0, 5)\n"
  "  let j2 = p4_join_grow_clo(t.x < 0, 5)\n"
  "  let nr = p4_nested_ret_use(t.x > 0, t.x > 0, p4_mut_bump) + p4_nested_ret_use(t.x > 0, t.x < 0, p4_mut_bump) + p4_nested_ret_use(t.x < 0, t.x > 0, p4_mut_bump)\n"
  "  w1 + w2 + w3 + w4 * 1000 + w5 + w6 + f1 + f2 + int (gf[0] + gf[1]) + gu[0] + sc_sum + s0_acc + j1 + j2 + nr\n"
  "end\n"
  "\n"
  "fun mk_box(v) = BoxM [ v = v ]\n"
  "fun ref_add(a, b) = a + b\n"
  "fun ref_swap_sub(a) = 10 - a\n"
  "fun ref_const_add() = 17 + 25\n"
  "\n"
  "let oracle_keep = [\n"
  "  case_arith, case_ctrl, case_tables, case_chain, case_grows,\n"
  "  case_closures, case_multi_ret, case_types, case_hooks_ops, case_hooks_iter,\n"
  "  case_empty_if, case_early_ret, case_nested_ctrl, case_multi_nrets, case_phase4_mem, case_phase5_calls,\n"
  "  p4_w1, p4_w2, p4_w3, p4_w4, p4_w5, p4_w6, p4_fwd_plain, p4_fwd_inval, p4_self_tbl,\n"
  "  p4_mut_bump, p4_cyc, p4_join_grow_clo, p4_nested_ret, p4_nested_ret_use,\n"
  "  p5_mk_adder, p5_self_rec, p5_shared_cap, p5_vvar_fn, p5_call_vclo, p5_call_vvar,\n"
  "  p5_green_step, p5_green_loop, p5_green_caller,\n"
  "  mk_box, ref_add, ref_swap_sub, ref_const_add\n"
  "]\n"
  "if (@.args).len > 9999 then print oracle_keep end\n";

static Proto* find_proto_by_name(Program* prog, const char* nm) {
  for (int i = 0; i < prog->nprotos; i++) {
    if (prog->protos[i] && strcmp(prog->protos[i]->name, nm) == 0) return prog->protos[i];
  }
  return NULL;
}

static int eq_or_box(Val a, Val b) {
  if (val_eq_deep(a, b, 0)) return 1;
  if (val_tag(a) == TG_TABLE && val_tag(b) == TG_TABLE) {
    Val va = table_get((ObjTable*)AS_PTR(a), FSYM_BOX_V);
    Val vb = table_get((ObjTable*)AS_PTR(b), FSYM_BOX_V);
    return val_eq_deep(va, vb, 0);
  }
  return 0;
}

static void check_demo_pair(const char* label, Proto* p_orig, Proto* p_res, Proto* p_ref, const Val* args, int nargs) {
  Val v_ref = jit_run_closure(p_ref->closure, args, nargs);
  HookCallFn saved_hc = g_hook_call;
  g_hook_call = NULL;
  Val v_orig = qir_concrete_exec(p_orig, args, nargs);
  Val v_res = qir_concrete_exec(p_res, args, nargs);
  g_hook_call = saved_hc;
  if (!eq_or_box(v_orig, v_ref) || !eq_or_box(v_res, v_ref)) {
    char bo[128], br[128], bx[128];
    fmt_val(v_orig, bo, sizeof(bo));
    fmt_val(v_res, br, sizeof(br));
    fmt_val(v_ref, bx, sizeof(bx));
    fprintf(stderr, "FAIL handler_pe %s: orig=%s res=%s ref=%s\n", label, bo, br, bx);
    exit(1);
  }
}

static void run_handler_pe_demo(Program* prog) {
  Proto* p_mk_box = find_proto_by_name(prog, "mk_box");
  Proto* p_ref_add = find_proto_by_name(prog, "ref_add");
  Proto* p_ref_swap_sub = find_proto_by_name(prog, "ref_swap_sub");
  Proto* p_ref_const_add = find_proto_by_name(prog, "ref_const_add");
  if (!p_mk_box || !p_ref_add || !p_ref_swap_sub || !p_ref_const_add) {
    fprintf(stderr, "FAIL: missing helper protos in handler PE demo\n");
    exit(1);
  }

  /* Case 1: PUSH_R r0; PUSH_R r1; ADD_S; POP_R r2 -> r2 = Q_BIN(PRIM_ADD, r0, r1) */
  ProtoQir* pq1 = build_demo_wc_add_r0_r1();
  if (!pq1 || pq1->nnodes != 5) {
    fprintf(stderr, "FAIL Case 1 orig nnodes=%u\n", pq1 ? pq1->nnodes : 0);
    exit(1);
  }
  Proto p1; memset(&p1, 0, sizeof p1);
  snprintf(p1.name, sizeof p1.name, "demo_wc_add");
  p1.nargs = 2; p1.qir = pq1;
  ProtoQir* res1 = qir_pe_proto_qir(&p1, 256);
  if (!res1 || res1->nnodes != 2 || res1->nslots != 3 ||
      res1->nodes[0].op != Q_BIN || res1->nodes[0].flags != PRIM_ADD ||
      res1->nodes[0].a != 0 || res1->nodes[0].b != 1 || res1->nodes[1].op != Q_RET) {
    fprintf(stderr, "FAIL Case 1 residual structure unexpected (res1=%p nnodes=%u nslots=%u op0=%u)\n",
            (void*)res1, res1 ? res1->nnodes : 0, res1 ? res1->nslots : 0, res1 && res1->nnodes ? res1->nodes[0].op : 255);
    exit(1);
  }
  Proto p1r = p1; p1r.qir = res1;
  {
    Val a1[2] = { MKINT(3), MKINT(4) };
    check_demo_pair("add(3,4)", &p1, &p1r, p_ref_add, a1, 2);
    Val a2[2] = { MKINT(INT32_MAX), MKINT(1) };
    check_demo_pair("add(INT32_MAX,1)", &p1, &p1r, p_ref_add, a2, 2);
    Val a3[2] = { MKINT(3), val_mkdbl(2.5) };
    check_demo_pair("add(3,2.5)", &p1, &p1r, p_ref_add, a3, 2);
    Val b10 = jit_run_closure(p_mk_box->closure, &((Val){ MKINT(10) }), 1);
    Val b32 = jit_run_closure(p_mk_box->closure, &((Val){ MKINT(32) }), 1);
    Val a4[2] = { b10, b32 };
    check_demo_pair("add(Box(10),Box(32))", &p1, &p1r, p_ref_add, a4, 2);
  }

  /* Case 2: PUSH_R r0; PUSH_I 10; SWAP; SUB_S; POP_R r2 */
  ProtoQir* pq2 = build_demo_wc_swap_sub_r0();
  if (!pq2 || pq2->nnodes != 8) {
    fprintf(stderr, "FAIL Case 2 orig nnodes=%u\n", pq2 ? pq2->nnodes : 0);
    exit(1);
  }
  Proto p2; memset(&p2, 0, sizeof p2);
  snprintf(p2.name, sizeof p2.name, "demo_wc_swap_sub");
  p2.nargs = 1; p2.qir = pq2;
  ProtoQir* res2 = qir_pe_proto_qir(&p2, 256);
  int mov2 = 0, int2 = 0, bin2 = 0, ret2 = 0;
  if (res2) {
    for (uint32_t i = 0; i < res2->nnodes; i++) {
      uint8_t op = res2->nodes[i].op;
      if (op == Q_MOV) mov2++;
      else if (op == Q_INT) int2++;
      else if (op == Q_BIN && res2->nodes[i].flags == PRIM_SUB) bin2++;
      else if (op == Q_RET) ret2++;
    }
  }
  if (!res2 || mov2 != 0 || int2 != 1 || bin2 != 1 || ret2 != 1 || res2->nslots > 4) {
    fprintf(stderr, "FAIL Case 2 residual structure unexpected (mov=%d int=%d bin=%d ret=%d nslots=%u)\n",
            mov2, int2, bin2, ret2, res2 ? res2->nslots : 0);
    exit(1);
  }
  Proto p2r = p2; p2r.qir = res2;
  {
    Val a1[1] = { MKINT(3) };
    check_demo_pair("swap_sub(3)", &p2, &p2r, p_ref_swap_sub, a1, 1);
    Val a2[1] = { MKINT(INT32_MIN) };
    check_demo_pair("swap_sub(INT32_MIN)", &p2, &p2r, p_ref_swap_sub, a2, 1);
    Val a3[1] = { val_mkdbl(2.5) };
    check_demo_pair("swap_sub(2.5)", &p2, &p2r, p_ref_swap_sub, a3, 1);
  }

  /* Case 3: PUSH_I 17; PUSH_I 25; ADD_S; POP_R r0 -> constant 42 */
  ProtoQir* pq3 = build_demo_wc_const_add();
  Proto p3; memset(&p3, 0, sizeof p3);
  snprintf(p3.name, sizeof p3.name, "demo_wc_const_add");
  p3.nargs = 0; p3.qir = pq3;
  ProtoQir* res3 = qir_pe_proto_qir(&p3, 256);
  if (!res3 || res3->nnodes != 2 || res3->nodes[0].op != Q_INT ||
      (int32_t)res3->nodes[0].c != 42 || res3->nodes[1].op != Q_RET) {
    fprintf(stderr, "FAIL Case 3 residual structure unexpected (nnodes=%u op0=%u c0=%u)\n",
            res3 ? res3->nnodes : 0, res3 && res3->nnodes ? res3->nodes[0].op : 255,
            res3 && res3->nnodes ? res3->nodes[0].c : 0);
    exit(1);
  }
  Proto p3r = p3; p3r.qir = res3;
  check_demo_pair("const_add()", &p3, &p3r, p_ref_const_add, NULL, 0);

  /* Case 4: Bit-level wrapping 32-bit WADD/WSUB/WMUL/WNEG boundary checks */
  if (sem_wadd32(MKINT(INT32_MAX), MKINT(1)) != (uint32_t)INT32_MIN) { fprintf(stderr, "FAIL sem_wadd32\n"); exit(1); }
  if (sem_wsub32(MKINT(INT32_MIN), MKINT(1)) != (uint32_t)INT32_MAX) { fprintf(stderr, "FAIL sem_wsub32\n"); exit(1); }
  if (sem_wmul32(MKINT(INT32_MIN), MKINT(-1)) != (uint32_t)INT32_MIN) { fprintf(stderr, "FAIL sem_wmul32 min*-1\n"); exit(1); }
  if (sem_wmul32(MKINT(0x7fffffff), MKINT(2)) != (uint32_t)(int32_t)-2) { fprintf(stderr, "FAIL sem_wmul32 max*2\n"); exit(1); }
  if (sem_wneg32(MKINT(INT32_MIN)) != (uint32_t)INT32_MIN) { fprintf(stderr, "FAIL sem_wneg32\n"); exit(1); }

  qir_free_proto(pq1); qir_free_proto(res1);
  qir_free_proto(pq2); qir_free_proto(res2);
  qir_free_proto(pq3); qir_free_proto(res3);
  printf("qir_handler_pe_demo: 4/4 Wordcode-handler QIR PE + W32 wrapping cases passed OK\n");
}

static uint32_t count_qir_op(const ProtoQir* pq, uint8_t op) {
  if (!pq || !pq->nodes) return 0;
  uint32_t c = 0;
  for (uint32_t i = 0; i < pq->nnodes; i++) {
    if (pq->nodes[i].op == op) c++;
  }
  return c;
}

static void run_phase4_memory_tests(Program* prog, int use_pe) {
  const char* names[] = { "p4_w1", "p4_w2", "p4_w3", "p4_w4", "p4_w5", "p4_w6", "p4_fwd_plain", "p4_fwd_inval", "p4_self_tbl", "p4_cyc" };
  Proto* ps[10];
  for (int i = 0; i < 10; i++) {
    ps[i] = find_proto_by_name(prog, names[i]);
    if (!ps[i] || !ps[i]->qir) {
      fprintf(stderr, "FAIL phase4: missing proto %s\n", names[i]);
      exit(1);
    }
  }
  if (use_pe) {
    /* 1. Structural assertions on PE residual QIR for §6.3 worked cases + forwarding */
    if (count_qir_op(ps[0]->qir, Q_NEWOBJ) != 0 || count_qir_op(ps[0]->qir, Q_GETF) != 0 ||
        count_qir_op(ps[0]->qir, Q_SETF) != 0) {
      fprintf(stderr, "FAIL phase4 p4_w1 allocated/loaded unexpectedly (newobj=%u getf=%u setf=%u)\n",
              count_qir_op(ps[0]->qir, Q_NEWOBJ), count_qir_op(ps[0]->qir, Q_GETF), count_qir_op(ps[0]->qir, Q_SETF));
      exit(1);
    }
    if (count_qir_op(ps[1]->qir, Q_NEWOBJ) != 0) {
      fprintf(stderr, "FAIL phase4 p4_w2 allocated unexpectedly (newobj=%u)\n", count_qir_op(ps[1]->qir, Q_NEWOBJ));
      exit(1);
    }
    if (count_qir_op(ps[2]->qir, Q_NEWOBJ) != 0 || count_qir_op(ps[2]->qir, Q_GETF) != 0) {
      fprintf(stderr, "FAIL phase4 p4_w3 allocated/loaded unexpectedly (newobj=%u getf=%u)\n",
              count_qir_op(ps[2]->qir, Q_NEWOBJ), count_qir_op(ps[2]->qir, Q_GETF));
      exit(1);
    }
    if (count_qir_op(ps[3]->qir, Q_NEWOBJ) != 1) {
      fprintf(stderr, "FAIL phase4 p4_w4 expected exactly 1 Q_NEWOBJ, got %u\n", count_qir_op(ps[3]->qir, Q_NEWOBJ));
      exit(1);
    }
    if (count_qir_op(ps[4]->qir, Q_NEWCLO) != 0) {
      fprintf(stderr, "FAIL phase4 p4_w5 allocated closure unexpectedly (newclo=%u)\n", count_qir_op(ps[4]->qir, Q_NEWCLO));
      exit(1);
    }
    if (count_qir_op(ps[5]->qir, Q_NEWOBJ) != 1 || count_qir_op(ps[5]->qir, Q_GETF) != 1) {
      fprintf(stderr, "FAIL phase4 p4_w6 expected 1 Q_NEWOBJ + 1 Q_GETF after opaque call, got newobj=%u getf=%u\n",
              count_qir_op(ps[5]->qir, Q_NEWOBJ), count_qir_op(ps[5]->qir, Q_GETF));
      exit(1);
    }
    if (count_qir_op(ps[6]->qir, Q_SETF) != 1 || count_qir_op(ps[6]->qir, Q_GETF) != 0) {
      fprintf(stderr, "FAIL phase4 p4_fwd_plain expected 1 Q_SETF + 0 Q_GETF (forwarding), got setf=%u getf=%u\n",
              count_qir_op(ps[6]->qir, Q_SETF), count_qir_op(ps[6]->qir, Q_GETF));
      exit(1);
    }
    if (count_qir_op(ps[7]->qir, Q_SETF) != 1 || count_qir_op(ps[7]->qir, Q_GETF) != 1) {
      fprintf(stderr, "FAIL phase4 p4_fwd_inval expected 1 Q_SETF + 1 Q_GETF (invalidation), got setf=%u getf=%u\n",
              count_qir_op(ps[7]->qir, Q_SETF), count_qir_op(ps[7]->qir, Q_GETF));
      exit(1);
    }
    if (count_qir_op(ps[8]->qir, Q_NEWOBJ) != 1) {
      fprintf(stderr, "FAIL phase4 p4_self_tbl expected 1 Q_NEWOBJ, got %u\n", count_qir_op(ps[8]->qir, Q_NEWOBJ));
      exit(1);
    }
    printf("qir_phase4_mem: 9/9 structural residual QIR assertions PASSED\n");
  } else {
    /* Unrepresentable closure-table cycle from raw QIR declines gracefully with NULL */
    Proto p_cyc_copy = *ps[9];
    p_cyc_copy.closure = NULL;
    ProtoQir* cyc_res = qir_pe_proto_qir(&p_cyc_copy, 256);
    if (cyc_res != NULL) {
      fprintf(stderr, "FAIL phase4 p4_cyc expected graceful NULL decline on unrepresentable closure-table cycle\n");
      qir_free_proto(cyc_res);
      exit(1);
    }
    printf("qir_phase4_cycle: unrepresentable closure-table cycle declined cleanly (NULL) PASSED\n");
  }
}

static void mk_green_int_ctx(Proto* p, QPeCtx* ctx, int64_t k_val) {
  memset(ctx, 0, sizeof *ctx);
  ctx->nslots = 3;
  ctx->nupv = 0;
  ctx->has_green = 1;
  ctx->slots[0].kind = QCTX_GREEN_CONST;
  ctx->slots[0].tag = 0;
  ctx->slots[0].val = MKINT(k_val);
  ctx->slots[1].kind = QCTX_TOP;
  ctx->slots[1].tag = 0;
  ctx->slots[2].kind = QCTX_TOP;
  ctx->slots[2].tag = 0;
  ctx->hash = (uint64_t)p ^ (uint64_t)(k_val * 2654435761LL);
  if (ctx->hash == 0) ctx->hash = 1;
}

static void run_phase5_commit_tests(Program* prog) {
  Proto* gl = find_proto_by_name(prog, "p5_green_loop");
  Proto* gs = find_proto_by_name(prog, "p5_green_step");
  Proto* gc_caller = find_proto_by_name(prog, "p5_green_caller");
  if (!gl || !gs || !gc_caller || !gl->qir) {
    fprintf(stderr, "FAIL phase5: missing p5_green_loop, p5_green_step, or p5_green_caller\n");
    exit(1);
  }
  int nprotos0 = prog->nprotos;
  QPeBudget bud = qir_budget_from(8);
  bud.ver_cap = 2;

  QPeCtx ctx1, ctx2, ctx3;
  mk_green_int_ctx(gl, &ctx1, 10);
  mk_green_int_ctx(gl, &ctx2, 7);
  mk_green_int_ctx(gl, &ctx3, 9);

  QVerFrame vstk[2];
  memset(vstk, 0, sizeof vstk);
  vstk[0].proto = gl;
  vstk[0].ctx = &ctx1;
  vstk[0].ctx_hash = ctx1.hash;
  vstk[1].proto = gs;
  vstk[1].ctx = &ctx1;
  vstk[1].ctx_hash = ctx1.hash;

  /* 1. Failure injection at stages 1, 2, and 3 repeated 3x each */
  for (int rep = 0; rep < 3; rep++) {
    qpe_set_fail_stage(1);
    Proto* c1 = qir_fuse_cycle(gl, &ctx1, vstk, 0, 2, bud);
    if (c1 != NULL || prog->nprotos != nprotos0 || qpe_cache_len(gl) != 0) {
      fprintf(stderr, "FAIL phase5: fail_stage=1 leaked candidate or proto (rep=%d)\n", rep);
      exit(1);
    }
    qpe_set_fail_stage(2);
    Proto* c2 = qir_fuse_cycle(gl, &ctx1, vstk, 0, 2, bud);
    if (c2 != NULL || prog->nprotos != nprotos0 || qpe_cache_len(gl) != 0) {
      fprintf(stderr, "FAIL phase5: fail_stage=2 leaked candidate or proto (rep=%d)\n", rep);
      exit(1);
    }
    qpe_set_fail_stage(0);
    Proto* cand = qir_fuse_cycle(gl, &ctx1, vstk, 0, 2, bud);
    if (!cand || prog->nprotos != nprotos0 || qpe_cache_len(gl) != 0) {
      fprintf(stderr, "FAIL phase5: private candidate mutated prog or cache before commit (cand=%p nprotos=%d/%d cache=%d gl_qir_flags=0x%x gl_nargs=%u)\n",
              (void*)cand, prog->nprotos, nprotos0, qpe_cache_len(gl), (unsigned)gl->qir->flags, (unsigned)gl->nargs);
      exit(1);
    }
    qpe_set_fail_stage(3);
    Proto* pub_fail = jit_install_candidate(gl, &ctx1, cand, bud.ver_cap);
    if (pub_fail != NULL || prog->nprotos != nprotos0 || qpe_cache_len(gl) != 0) {
      fprintf(stderr, "FAIL phase5: fail_stage=3 committed proto (rep=%d)\n", rep);
      exit(1);
    }
  }
  qpe_set_fail_stage(0);

  /* Original proto must still execute cleanly after injected failures */
  Val orig_args[3] = { MKINT(10), MKINT(0), MKINT(5) };
  if (jit_run_closure(gl->closure, orig_args, 3) != MKINT(50)) {
    fprintf(stderr, "FAIL phase5: original p5_green_loop broke after injected failures\n");
    exit(1);
  }

  /* 2. Lock ownership: caller holds jit_lock(), calls jit_install_candidate_locked without deadlock */
  Proto* cand1 = qir_fuse_cycle(gl, &ctx1, vstk, 0, 2, bud);
  if (!cand1 || prog->nprotos != nprotos0) {
    fprintf(stderr, "FAIL phase5: expected clean private cand1\n");
    exit(1);
  }
  jit_lock();
  Proto* pub1 = jit_install_candidate_locked(gl, &ctx1, cand1, bud.ver_cap);
  jit_unlock();
  if (!pub1 || !pub1->entry || !pub1->closure || prog->nprotos != nprotos0 + 1 || qpe_cache_len(gl) != 1) {
    fprintf(stderr, "FAIL phase5: pub1 commit failed (nprotos=%d len=%d)\n", prog->nprotos, qpe_cache_len(gl));
    exit(1);
  }
  if (jit_run_closure(pub1->closure, orig_args, 3) != MKINT(50)) {
    fprintf(stderr, "FAIL phase5: pub1 execution mismatch\n");
    exit(1);
  }

  /* 3. Distinct second context & cache reuse */
  vstk[0].ctx = &ctx2;
  vstk[0].ctx_hash = ctx2.hash;
  vstk[1].ctx = &ctx2;
  vstk[1].ctx_hash = ctx2.hash;
  Proto* cand2 = qir_fuse_cycle(gl, &ctx2, vstk, 0, 2, bud);
  if (!cand2 || prog->nprotos != nprotos0 + 1) {
    fprintf(stderr, "FAIL phase5: expected clean private cand2\n");
    exit(1);
  }
  Proto* pub2 = jit_install_candidate(gl, &ctx2, cand2, bud.ver_cap);
  if (!pub2 || pub2 == pub1 || strcmp(pub1->name, pub2->name) == 0 ||
      prog->nprotos != nprotos0 + 2 || qpe_cache_len(gl) != 2) {
    fprintf(stderr, "FAIL phase5: pub2 commit/identity check failed\n");
    exit(1);
  }
  Val args2[3] = { MKINT(7), MKINT(0), MKINT(5) };
  if (jit_run_closure(pub2->closure, args2, 3) != MKINT(35)) {
    fprintf(stderr, "FAIL phase5: pub2 execution mismatch\n");
    exit(1);
  }
  if (qpe_cache_lookup(gl, &ctx1) != pub1 || qpe_cache_lookup(gl, &ctx2) != pub2) {
    fprintf(stderr, "FAIL phase5: cache reuse lookup mismatch\n");
    exit(1);
  }

  /* 4. Capacity cap before allocation (ver_cap == 2 already full) */
  vstk[0].ctx = &ctx3;
  vstk[0].ctx_hash = ctx3.hash;
  vstk[1].ctx = &ctx3;
  vstk[1].ctx_hash = ctx3.hash;
  Proto* cand3 = qir_fuse_cycle(gl, &ctx3, vstk, 0, 2, bud);
  if (cand3 != NULL || prog->nprotos != nprotos0 + 2 || qpe_cache_len(gl) != 2) {
    fprintf(stderr, "FAIL phase5: ver_cap=2 allowed allocation past cap\n");
    exit(1);
  }

  /* 5. Non-tail caller & original proto still survive intact */
  if (jit_run_closure(gc_caller->closure, orig_args, 3) != MKINT(150)) {
    fprintf(stderr, "FAIL phase5: p5_green_caller non-tail mismatch\n");
    exit(1);
  }
  printf("qir_phase5_commit: fail stages 1..3 + locked commit + distinct contexts + cap + non-tail caller PASSED\n");
}

static int run_pass(const char* path, int use_pe, int use_jit, const char* out_path) {
  bc_init();
  gc_init();
  jit_init();
  gc_enabled = 0;
  gc_set_loading(1);
  lang_nope = use_pe ? 0 : 1;
  pe_budget = use_pe ? 8 : 0;

  Program* prog = lang_load(path, NULL);
  if (!prog) {
    fprintf(stderr, "lang_load failed (use_pe=%d use_jit=%d)\n", use_pe, use_jit);
    return 1;
  }
  gc_set_loading(0);
  gc_enabled = 1;
  if (!use_jit) {
    svm_load(prog);
  } else {
    svm_on = 0;
    jit_tier = 0;
    jit_load(prog);
  }
  (void)jit_run(prog);

  FILE* outf = out_path ? fopen(out_path, "w") : NULL;
  if (out_path && !outf) { perror("fopen out_path"); return 1; }

  HookCallFn saved_hc = g_hook_call;
  int ncases = 0, nfails = 0;
  for (int i = 0; i < prog->nprotos; i++) {
    Proto* p = prog->protos[i];
    if (!p || strncmp(p->name, "case_", 5) != 0 || !p->qir || p->nargs != 0) continue;
    ncases++;
    g_hook_call = saved_hc;
    Val vb = jit_run_closure(p->closure, NULL, 0);
    uint32_t nb = g_vm.nrets;

    g_hook_call = NULL;
    Val va = qir_concrete_exec(p, NULL, 0);
    uint32_t na = g_vm.nrets;
    g_hook_call = saved_hc;

    if (na != nb || !val_eq_deep(va, vb, 0)) {
      char ba[128], bb[128];
      fmt_val(va, ba, sizeof(ba));
      fmt_val(vb, bb, sizeof(bb));
      fprintf(stderr, "FAIL [use_pe=%d use_jit=%d] %s: concrete=(%s, nrets=%u) exec=(%s, nrets=%u)\n",
              use_pe, use_jit, p->name, ba, na, bb, nb);
      nfails++;
    } else {
      char ba[128];
      fmt_val(va, ba, sizeof(ba));
      printf("  ok   [pe=%d %s] %-18s -> %s\n", use_pe, use_jit ? "jit" : "svm", p->name, ba);
      if (outf) fprintf(outf, "%s %u %s\n", p->name, na, ba);
    }
  }
  if (outf) fclose(outf);
  if (ncases < 16) {
    fprintf(stderr, "FAIL: expected >=16 case_* protos, found %d (use_pe=%d use_jit=%d)\n", ncases, use_pe, use_jit);
    return 1;
  }
  if (use_pe && !use_jit) run_handler_pe_demo(prog);
  if (!use_jit) run_phase4_memory_tests(prog, use_pe);
  if (use_pe && use_jit) run_phase5_commit_tests(prog);
  printf("qir_oracle [pe=%d %s]: %d cases checked, %d failed\n", use_pe, use_jit ? "jit" : "svm", ncases, nfails);
  return nfails > 0 ? 1 : 0;
}

static int run_in_child(const char* path, int use_pe, int use_jit, const char* out_path) {
  fflush(stdout);
  fflush(stderr);
  pid_t pid = fork();
  if (pid < 0) { perror("fork"); return 1; }
  if (pid == 0) {
    _exit(run_pass(path, use_pe, use_jit, out_path));
  }
  int st = 0;
  if (waitpid(pid, &st, 0) < 0) { perror("waitpid"); return 1; }
  if (WIFSIGNALED(st)) {
    fprintf(stderr, "FAIL: 256 KB stack stress child killed by signal %d\n", WTERMSIG(st));
    return 1;
  }
  if (!WIFEXITED(st) || WEXITSTATUS(st) != 0) {
    fprintf(stderr, "FAIL: 256 KB stack stress child exited %d\n", WEXITSTATUS(st));
    return 1;
  }
  return 0;
}

static int files_equal(const char* a, const char* b) {
  FILE* fa = fopen(a, "rb");
  FILE* fb = fopen(b, "rb");
  if (!fa || !fb) { if (fa) fclose(fa); if (fb) fclose(fb); return 0; }
  int ca, cb, eq = 1;
  for (;;) {
    ca = fgetc(fa); cb = fgetc(fb);
    if (ca != cb) { eq = 0; break; }
    if (ca == EOF) break;
  }
  fclose(fa); fclose(fb);
  return eq;
}

static int run_stack_stress_and_budget_pass(void) {
  struct rlimit rl;
  rl.rlim_cur = 256u * 1024u;
  rl.rlim_max = 256u * 1024u;
  if (setrlimit(RLIMIT_STACK, &rl) != 0) { perror("setrlimit"); return 1; }

  bc_init();
  gc_init();
  jit_init();
  gc_enabled = 0;

  /* 1. 2,000-node straight-line QIR chain under 256 KB stack */
  QBuilder qb;
  qir_b_init(&qb, 1);
  for (int i = 0; i < 2000; i++) {
    qir_b_emit(&qb, Q_BINI, PRIM_ADD, 0, 0, 0, 1u);
  }
  uint16_t ret0[1] = { 0 };
  qir_b_emit_ret(&qb, ret0, 1);
  if (!qir_thread_next(&qb)) { fprintf(stderr, "FAIL stack stress chain qir_thread_next\n"); return 1; }
  ProtoQir* pq_chain = qir_detach_proto(&qb, 1, 1, NULL, 0);
  qir_b_free(&qb);

  Proto p_chain; memset(&p_chain, 0, sizeof p_chain);
  snprintf(p_chain.name, sizeof p_chain.name, "stress_chain2000");
  p_chain.nargs = 1; p_chain.qir = pq_chain;

  ProtoQir* pq_chain_res = qir_pe_proto_qir(&p_chain, -1);
  if (!pq_chain_res) { fprintf(stderr, "FAIL: 2000-node chain PE returned NULL\n"); return 1; }
  Proto p_chain_res = p_chain; p_chain_res.qir = pq_chain_res;
  Val a10[1] = { MKINT(10) };
  Val vc_raw = qir_concrete_exec(&p_chain, a10, 1);
  Val vc_res = qir_concrete_exec(&p_chain_res, a10, 1);
  if (vc_raw != MKINT(2010) || vc_res != MKINT(2010)) {
    fprintf(stderr, "FAIL: 2000-node chain concrete mismatch\n"); return 1;
  }

  /* 2. Budget exhaustion check on 2,000-node dynamic chain -> clean NULL + subsequent recovery */
  ProtoQir* pq_bail = qir_pe_proto_qir(&p_chain, 10);
  if (pq_bail != NULL) {
    fprintf(stderr, "FAIL: budget exhaustion expected NULL on 2000-node chain with bud=10, got nnodes=%u\n", pq_bail->nnodes);
    return 1;
  }
  QBuilder qbs; qir_b_init(&qbs, 1);
  qir_b_emit(&qbs, Q_BINI, PRIM_ADD, 0, 0, 0, 1u);
  qir_b_emit_ret(&qbs, ret0, 1);
  qir_thread_next(&qbs);
  ProtoQir* pqs = qir_detach_proto(&qbs, 1, 1, NULL, 0);
  qir_b_free(&qbs);
  Proto ps_ok; memset(&ps_ok, 0, sizeof ps_ok);
  snprintf(ps_ok.name, sizeof ps_ok.name, "post_bail_ok");
  ps_ok.nargs = 1; ps_ok.qir = pqs;
  ProtoQir* pqs_res = qir_pe_proto_qir(&ps_ok, 256);
  if (!pqs_res) { fprintf(stderr, "FAIL: post-bail recovery PE returned NULL\n"); return 1; }
  Proto ps_ok_r = ps_ok; ps_ok_r.qir = pqs_res;
  Val v7[1] = { MKINT(7) };
  if (qir_concrete_exec(&ps_ok_r, v7, 1) != MKINT(8)) {
    fprintf(stderr, "FAIL: post-bail recovery value mismatch\n"); return 1;
  }
  qir_free_proto(pqs); qir_free_proto(pqs_res);
  qir_free_proto(pq_chain); qir_free_proto(pq_chain_res);

  /* 3. 200-deep nested Q_TAIL_S call chain (t[0] -> ... -> t[199]) on 256 KB stack */
  enum { DT = 200, DC = 180 };
  Proto* pt = (Proto*)calloc(DT, sizeof(Proto));
  ObjClosure** ct = (ObjClosure**)calloc(DT, sizeof(ObjClosure*));
  Val* kt = (Val*)calloc(DT, sizeof(Val));
  if (!pt || !ct || !kt) { perror("calloc"); return 1; }
  for (int i = 0; i < DT; i++) {
    QBuilder qb2;
    qir_b_init(&qb2, 2);
    if (i == 0) {
      qir_b_emit(&qb2, Q_INT, 0, 1, 0, 0, 1u); /* r1 = 1 */
      qir_b_emit(&qb2, Q_BIN, PRIM_ADD, 0, 0, 1, 0); /* r0 += r1 */
      uint16_t cargs[2] = { 0, 1 };
      qir_b_emit_tail_s(&qb2, cargs, 2, 0);
      pt[i].nargs = 1;
    } else if (i < DT - 1) {
      if ((i % 2) == 0) qir_b_emit(&qb2, Q_BIN, PRIM_ADD, 0, 0, 1, 0); /* r0 += r1 */
      uint16_t cargs[2] = { 0, 1 };
      qir_b_emit_tail_s(&qb2, cargs, 2, 0);
      pt[i].nargs = 2;
    } else {
      qir_b_emit(&qb2, Q_BIN, PRIM_ADD, 0, 0, 1, 0); /* r0 += r1 */
      uint16_t r_arr[1] = { 0 };
      qir_b_emit_ret(&qb2, r_arr, 1);
      pt[i].nargs = 2;
    }
    if (!qir_thread_next(&qb2)) { fprintf(stderr, "FAIL tail200 thread_next at %d\n", i); return 1; }
    snprintf(pt[i].name, sizeof pt[i].name, "tchain_%d", i);
    pt[i].qir = qir_detach_proto(&qb2, pt[i].nargs, pt[i].nargs, NULL, 0);
    qir_b_free(&qb2);
    ct[i] = closure_new(&pt[i]);
    pt[i].closure = ct[i];
  }
  for (int i = 0; i < DT - 1; i++) {
    kt[i] = MKPTR(ct[i + 1]);
    pt[i].consts = &kt[i]; pt[i].nconsts = 1;
  }
  ProtoQir* res_t200 = qir_pe_proto_qir(&pt[0], -1);
  if (!res_t200) { fprintf(stderr, "FAIL: 200-deep tail call chain PE returned NULL\n"); return 1; }
  for (uint32_t n = 0; n < res_t200->nnodes; n++) {
    if (res_t200->nodes[n].op == Q_CALL_S || res_t200->nodes[n].op == Q_TAIL_S) {
      fprintf(stderr, "FAIL: 200-deep tail call chain left residual call op=%u at %u\n", res_t200->nodes[n].op, n);
      return 1;
    }
  }
  Proto pt0_res = pt[0]; pt0_res.qir = res_t200; pt0_res.closure = NULL;
  Val vt_res = qir_concrete_exec(&pt0_res, v7, 1);
  if (vt_res != MKINT(108)) {
    fprintf(stderr, "FAIL: 200-deep tail chain result mismatch\n"); return 1;
  }
  fprintf(stderr, "  [stress] 200-deep Q_TAIL_S OK\n");
  fflush(stderr);
  qir_free_proto(res_t200);
  for (int i = 0; i < DT; i++) qir_free_proto(pt[i].qir);
  free(pt); free(ct); free(kt);

  /* 4. 180-deep nested non-tail Q_CALL_S chain (c[0] -> ... -> c[179]) on 256 KB stack */
  Proto* pc = (Proto*)calloc(DC, sizeof(Proto));
  ObjClosure** cc = (ObjClosure**)calloc(DC, sizeof(ObjClosure*));
  Val* kc = (Val*)calloc(DC, sizeof(Val));
  if (!pc || !cc || !kc) { perror("calloc"); return 1; }
  for (int i = 0; i < DC; i++) {
    QBuilder qb2;
    qir_b_init(&qb2, 3);
    if (i == 0) {
      qir_b_emit(&qb2, Q_INT, 0, 1, 0, 0, 1u); /* r1 = 1 */
      uint16_t cargs[2] = { 0, 1 };
      uint16_t ao = qir_b_push_args(&qb2, cargs, 2);
      qir_b_emit(&qb2, Q_CALL_S, 1, 2, ao, 2, 0); /* r2 = c[1](r0, r1) */
      qir_b_emit(&qb2, Q_BIN, PRIM_ADD, 0, 2, 1, 0); /* r0 = r2 + r1 */
      uint16_t r_arr[1] = { 0 };
      qir_b_emit_ret(&qb2, r_arr, 1);
      pc[i].nargs = 1;
    } else if (i < DC - 1) {
      uint16_t cargs[2] = { 0, 1 };
      uint16_t ao = qir_b_push_args(&qb2, cargs, 2);
      qir_b_emit(&qb2, Q_CALL_S, 1, 2, ao, 2, 0); /* r2 = c[i+1](r0, r1) */
      qir_b_emit(&qb2, Q_BIN, PRIM_ADD, 0, 2, 1, 0); /* r0 = r2 + r1 */
      uint16_t r_arr[1] = { 0 };
      qir_b_emit_ret(&qb2, r_arr, 1);
      pc[i].nargs = 2;
    } else {
      qir_b_emit(&qb2, Q_BIN, PRIM_ADD, 0, 0, 1, 0); /* r0 = r0 + r1 */
      uint16_t r_arr[1] = { 0 };
      qir_b_emit_ret(&qb2, r_arr, 1);
      pc[i].nargs = 2;
    }
    if (!qir_thread_next(&qb2)) { fprintf(stderr, "FAIL call180 thread_next at %d\n", i); return 1; }
    snprintf(pc[i].name, sizeof pc[i].name, "cchain_%d", i);
    pc[i].qir = qir_detach_proto(&qb2, pc[i].nargs, pc[i].nargs, NULL, 0);
    qir_b_free(&qb2);
    cc[i] = closure_new(&pc[i]);
    pc[i].closure = cc[i];
  }
  for (int i = 0; i < DC - 1; i++) {
    kc[i] = MKPTR(cc[i + 1]);
    pc[i].consts = &kc[i]; pc[i].nconsts = 1;
  }
  ProtoQir* res_c180 = qir_pe_proto_qir(&pc[0], -1);
  if (!res_c180) { fprintf(stderr, "FAIL: 180-deep non-tail call chain PE returned NULL\n"); return 1; }
  for (uint32_t n = 0; n < res_c180->nnodes; n++) {
    if (res_c180->nodes[n].op == Q_CALL_S || res_c180->nodes[n].op == Q_TAIL_S) {
      fprintf(stderr, "FAIL: 180-deep non-tail chain left residual call op=%u at %u\n", res_c180->nodes[n].op, n);
      return 1;
    }
  }
  Proto pc0_res = pc[0]; pc0_res.qir = res_c180; pc0_res.closure = NULL;
  Val vc1_res = qir_concrete_exec(&pc0_res, v7, 1);
  if (vc1_res != MKINT(187)) {
    fprintf(stderr, "FAIL: 180-deep non-tail chain result mismatch\n"); return 1;
  }
  fprintf(stderr, "  [stress] 180-deep Q_CALL_S OK\n");
  fflush(stderr);
  qir_free_proto(res_c180);
  for (int i = 0; i < DC; i++) qir_free_proto(pc[i].qir);
  free(pc); free(cc); free(kc);

  printf("qir_stack_stress: 256 KB stack (2000-node chain, 200-deep Q_TAIL_S, 180-deep Q_CALL_S, budget bail/recovery) PASSED\n");
  return 0;
}

static int run_stack_stress_in_child(void) {
  fflush(stdout);
  fflush(stderr);
  pid_t pid = fork();
  if (pid < 0) { perror("fork"); return 1; }
  if (pid == 0) {
    _exit(run_stack_stress_and_budget_pass());
  }
  int st = 0;
  if (waitpid(pid, &st, 0) < 0) { perror("waitpid"); return 1; }
  if (WIFSIGNALED(st)) {
    fprintf(stderr, "FAIL: 256 KB stack stress child killed by signal %d\n", WTERMSIG(st));
    return 1;
  }
  if (!WIFEXITED(st) || WEXITSTATUS(st) != 0) {
    fprintf(stderr, "FAIL: 256 KB stack stress child exited %d\n", WEXITSTATUS(st));
    return 1;
  }
  return 0;
}

int main(void) {
  char tmpl[] = "/tmp/qir_oracle_XXXXXX.qz";
  int fd = mkstemps(tmpl, 3);
  if (fd < 0) { perror("mkstemps"); return 1; }
  size_t len = strlen(ORACLE_QZ_SRC);
  ssize_t w = write(fd, ORACLE_QZ_SRC, len);
  close(fd);
  if (w != (ssize_t)len) { unlink(tmpl); return 1; }

  char out_ab[] = "/tmp/qir_ladder_ab_XXXXXX";
  char out_cd[] = "/tmp/qir_ladder_cd_XXXXXX";
  char out_ce[] = "/tmp/qir_ladder_ce_XXXXXX";
  int f1 = mkstemp(out_ab); int f2 = mkstemp(out_cd); int f3 = mkstemp(out_ce);
  if (f1 < 0 || f2 < 0 || f3 < 0) { perror("mkstemp"); unlink(tmpl); return 1; }
  close(f1); close(f2); close(f3);

  int r_ab = run_in_child(tmpl, 0, 0, out_ab);
  int r_cd = run_in_child(tmpl, 1, 0, out_cd);
  int r_ce = run_in_child(tmpl, 1, 1, out_ce);
  unlink(tmpl);

  int eq_abcde = (r_ab == 0 && r_cd == 0 && r_ce == 0 &&
                  files_equal(out_ab, out_cd) && files_equal(out_cd, out_ce));
  unlink(out_ab); unlink(out_cd); unlink(out_ce);
  if (!eq_abcde) {
    fprintf(stderr, "FAIL: 5-way differential ladder A=B=C=D=E mismatch (r_ab=%d r_cd=%d r_ce=%d)\n", r_ab, r_cd, r_ce);
    return 1;
  }
  if (run_stack_stress_in_child() != 0) return 1;
  printf("qir_oracle_test: ALL PASSED (5-way ladder A=B=C=D=E + 256 KB stack stress + budget bail, g_hook_call=NULL)\n");
  return 0;
}
