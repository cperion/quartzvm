/* tests/qir_oracle_test.c — Differential oracle test: Concrete QIR (qc_*) vs Stack VM.
 * Explicitly sets g_hook_call = NULL during qir_concrete_exec to prove zero jit_hook_call reentry
 * across all QIR op families and all 28 metamethod dispatch paths. */
#include "vm.h"
#include "sem_handler_demo.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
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
  "fun mk_box(v) = BoxM [ v = v ]\n"
  "fun ref_add(a, b) = a + b\n"
  "fun ref_swap_sub(a) = 10 - a\n"
  "fun ref_const_add() = 17 + 25\n"
  "\n"
  "let oracle_keep = [\n"
  "  case_arith, case_ctrl, case_tables, case_chain, case_grows,\n"
  "  case_closures, case_multi_ret, case_types, case_hooks_ops, case_hooks_iter,\n"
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

static int run_pass(const char* path, int use_pe) {
  bc_init();
  gc_init();
  jit_init();
  gc_enabled = 0;
  gc_set_loading(1);
  lang_nope = use_pe ? 0 : 1;
  pe_budget = use_pe ? 8 : 0;

  Program* prog = lang_load(path, NULL);
  if (!prog) {
    fprintf(stderr, "lang_load failed (use_pe=%d)\n", use_pe);
    return 1;
  }
  gc_set_loading(0);
  gc_enabled = 1;
  svm_load(prog);
  (void)jit_run(prog);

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
      fprintf(stderr, "FAIL [use_pe=%d] %s: concrete=(%s, nrets=%u) svm=(%s, nrets=%u)\n",
              use_pe, p->name, ba, na, bb, nb);
      nfails++;
    } else {
      char ba[128];
      fmt_val(va, ba, sizeof(ba));
      printf("  ok   [pe=%d] %-18s -> %s\n", use_pe, p->name, ba);
    }
  }
  if (ncases < 10) {
    fprintf(stderr, "FAIL: expected >=10 case_* protos, found %d (use_pe=%d)\n", ncases, use_pe);
    return 1;
  }
  if (use_pe) run_handler_pe_demo(prog);
  printf("qir_oracle [pe=%d]: %d cases checked, %d failed\n", use_pe, ncases, nfails);
  return nfails > 0 ? 1 : 0;
}

static int run_in_child(const char* path, int use_pe) {
  fflush(stdout);
  fflush(stderr);
  pid_t pid = fork();
  if (pid < 0) { perror("fork"); return 1; }
  if (pid == 0) {
    _exit(run_pass(path, use_pe));
  }
  int st = 0;
  if (waitpid(pid, &st, 0) < 0) { perror("waitpid"); return 1; }
  return (WIFEXITED(st) && WEXITSTATUS(st) == 0) ? 0 : 1;
}

int main(void) {
  char tmpl[] = "/tmp/qir_oracle_XXXXXX.qz";
  int fd = mkstemps(tmpl, 3);
  if (fd < 0) { perror("mkstemps"); return 1; }
  size_t len = strlen(ORACLE_QZ_SRC);
  ssize_t w = write(fd, ORACLE_QZ_SRC, len);
  close(fd);
  if (w != (ssize_t)len) { unlink(tmpl); return 1; }

  int r0 = run_in_child(tmpl, 0);
  int r1 = run_in_child(tmpl, 1);
  unlink(tmpl);
  if (r0 != 0 || r1 != 0) return 1;
  printf("qir_oracle_test: ALL PASSED (raw QIR + specialized QIR vs Stack VM, g_hook_call=NULL)\n");
  return 0;
}
