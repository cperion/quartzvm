/* vm/rt/test_rt.c — ASan + UBSan runtime verification harness for all 10 vm/rt units */
#include "vm.h"
#include "tilevm_actor.h"
#include <assert.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Phase 3-5 globals & minimal stubs for linking vm/rt standalone */
TLS_LE VmGlobals g_vm = {0};
TLS_LE Val g_r7 = V_NIL;
Val g_globals[MAX_GLOBALS] = {0};
Program* g_prog = NULL;

int svm_on = 0;
int jit_tier = 0;
int jit_resolve_frame(const void* sp, int* cursor, uintptr_t tier1_ip, const Proto* exp_proto, FrameLoc* out, int cap) {
  (void)sp; (void)cursor; (void)tier1_ip; (void)exp_proto; (void)out; (void)cap;
  return 0;
}
int svm_pc_of_ip(const Proto* p, uintptr_t w, uint32_t* out_pc) {
  (void)p; (void)w; (void)out_pc;
  return 0;
}
int sym_active_trace(FrameLoc* out, int cap) {
  (void)out; (void)cap;
  return 0;
}
Val jit_run_closure(ObjClosure* clo, const Val* args, int nargs) {
  (void)clo; (void)args; (void)nargs;
  return V_NIL;
}
void jit_attach_proto(Proto* p) { (void)p; }
void* sym_nl_save(void) { return NULL; }
void sym_nl_restore(void* p) { (void)p; }

/* Minimal asm_fn_* stubs for grow_iter_proto / vm_union_fn link */
int asm_fn_open(const char* name, int nargs, int nupv, int vararg, int over) {
  (void)name; (void)nargs; (void)nupv; (void)vararg; (void)over;
  return 0;
}
void asm_fn_op(int fid, int op, int32_t a) { (void)fid; (void)op; (void)a; }
void asm_fn_opr(int fid, int op, int reg, int32_t a) { (void)fid; (void)op; (void)reg; (void)a; }
void asm_fn_jmp(int fid, int op, int lbl) { (void)fid; (void)op; (void)lbl; }
void asm_fn_bind(int fid, int lbl) { (void)fid; (void)lbl; }
uint32_t asm_fn_const_val(int fid, Val v) { (void)fid; (void)v; return 0; }
Proto* asm_fn_finish(int fid, int nlocals) {
  (void)fid; (void)nlocals;
  Proto* p = (Proto*)calloc(1, sizeof(Proto));
  return p;
}

static Val dummy_hook_call(ObjClosure* clo, const Val* args, int nargs, Val* fp, uint32_t extent) {
  (void)fp; (void)extent;
  if (clo && clo->proto && clo->proto->cfunc) {
    return clo->proto->cfunc((Val*)args, nargs, NULL);
  }
  return V_NIL;
}

static Val slot_of_tbl(ObjTable* t, int idx) {
  return idx < TABLE_INLINE ? t->slot[idx] : t->ext->v[idx - TABLE_INLINE];
}

static void test_symtab(void) {
  assert(sym_intern("@meta") == SYM_META);
  assert(sym_intern("@add") == SYM_AT_ADD);
  assert(sym_intern("@or") == SYM_AT_OR);
  assert(sym_intern("len") == FSYM_LEN);
  assert(sym_intern("cap") == FSYM_CAP);
  assert(sym_intern("v") == FSYM_BOX_V);
  assert(sym_intern("_union") == FSYM_UNION);
  assert(sym_intern("_inst_meta") == FSYM_INST_META);
  assert(sym_intern("clear") == FSYM_CLEAR);
  assert(sym_intern("@name") == FSYM_AT_NAME);
  assert(sym_intern("@checked") == FSYM_AT_CHECKED);
  assert(FSYM_AT_CHECKED + 1 == SYM__PREINTERN_COUNT);
  assert(strcmp(sym_name(FSYM_LEN), "len") == 0);

  Val sv = sym_str_val(FSYM_LEN);
  assert(IS_PTR(sv) && ((ObjHeader*)AS_PTR(sv))->type == OBJ_GROW);
  assert((((ObjHeader*)AS_PTR(sv))->flags & OF_IMMORTAL) != 0);
  g_err_quiet = 1;
  uint32_t qsym = sym_intern("quiet_probe_only");
  Val qsv = sym_str_val(qsym);
  assert(IS_PTR(qsv) && (((ObjHeader*)AS_PTR(qsv))->flags & OF_IMMORTAL) == 0);
  g_err_quiet = 0;
  printf("  [ok] symtab (%u pre-interned syms + sym_str_val)\n", (unsigned)SYM__PREINTERN_COUNT);
}

static void test_gc_and_sstack(void) {
  uint8_t* mark[2];
  gc_sstack_mark(mark);

  /* Allocate across S0 slab boundary to exercise multi-slab audit rewind */
  void* p0 = vm_salloc(0, 64);
  void* p1 = vm_salloc(0, 64);
  assert(p0 != NULL && p1 != NULL && p1 != p0);
  gc_audit = 1;
  gc_sstack_reset(mark);
  gc_audit = 0;

  /* Immix small + medium + large allocations + GC collection */
  ObjTable* t = table_new_unrooted();
  Val tv = MKPTR(t);
  GcRoots r = { .regs = &tv, .mask = 1, .fp = NULL, .extent = 0, .rawmask = 0, .prev = NULL };
  gc_push_roots(&r);
  for (int i = 0; i < 300; i++) {
    ObjGrow* g = grow_from_str("hello_immix", 11, &r);
    assert(g->len == 11);
  }
  void* big = gc_alloc(16384, &r);
  assert(big != NULL && (((ObjHeader*)big)->flags & OF_LARGE) != 0);
  gc_stress = 1;
  ObjTable* t2 = (ObjTable*)gc_alloc(TABLE_SIZE, &r);
  OBJ_INIT(&t2->h, OBJ_TABLE, 0);
  gc_stress = 0;
  gc_collect(&r);
  gc_pop_roots();
  printf("  [ok] gc + S0/S1 multi-slab audit + Immix collect\n");
}

static void test_shapes(void) {
  ObjClosure* clo = vm_mk_builtin("dummy_shape", 1, NULL, 1);
  uint32_t ssym = sym_intern("sh_f");
  uint32_t csym = sym_intern("sh_c");
  uint32_t sh = 0;
  sh = shape_child(sh, ssym, TG_INT);
  assert(shape_find(sh, ssym) == 0);
  sh = shape_child_v(sh, csym, MKPTR(clo));
  assert(shape_find(sh, csym) == 1);

  Val out = V_NIL;
  assert(shape_field_const(sh, 1, &out) == 1 && out == MKPTR(clo));

  /* Overwrite const slot with same-tag different closure: drops const, keeps TG_CLOSURE */
  ObjClosure* clo2 = vm_mk_builtin("dummy_shape2", 1, NULL, 1);
  uint32_t sh2 = shape_store_v(sh, 1, MKPTR(clo2));
  assert(sh2 != sh);
  assert(shape_field_const(sh2, 1, &out) == 0);
  assert(shape_field_tag(sh2, 1) == TG_CLOSURE);

  /* Mismatch tag widens to FT_ANY */
  uint32_t sh3 = shape_store_v(sh2, 1, MKINT(42));
  assert(shape_field_tag(sh3, 1) == FT_ANY);

  /* Monotone TG_NIL -> concrete tag -> FT_ANY transition */
  uint32_t nsym = sym_intern("sh_nil");
  uint32_t shn0 = shape_child_v(0, nsym, V_NIL);
  assert(shape_field_tag(shn0, 0) == TG_NIL);
  uint32_t shn1 = shape_store_v(shn0, 0, MKINT(7));
  assert(shape_field_tag(shn1, 0) == TG_INT);
  uint32_t shn2 = shape_store(shn0, 0, TG_INT);
  assert(shn2 == shn1);
  uint32_t shn3 = shape_store_v(shn1, 0, V_NIL);
  assert(shape_field_tag(shn3, 0) == FT_ANY);
  uint32_t shn4 = shape_store(shn1, 0, TG_DBL);
  assert(shn4 == shn3);

  ObjTable* meta = table_new_unrooted();
  uint32_t shm = shape_set_meta(sh3, meta);
  assert(shape_meta(shm) == meta);
  printf("  [ok] shape (const specialization, store_v widen, meta)\n");
}

static void test_proto_types_grow_io(ObjTable* dot) {
  /* Prototype lookup + g_meta_type privacy wall */
  ObjTable* proto = table_new_unrooted();
  vm_set_field(proto, "x", MKINT(99));
  ObjTable* mid = table_new_unrooted();
  vm_set_field(mid, "@get", MKPTR(proto));
  ObjTable* meta = table_new_unrooted();
  vm_set_field(meta, "@get", MKPTR(mid));
  vm_set_field(meta, "@secret", MKINT(123));

  ObjTable* obj = table_new_unrooted();
  Val ov = MKPTR(obj);
  table_set_slot(&ov, SYM_META, MKPTR(meta), NULL, NULL, 0, 0);
  assert(AS_INT(vm_getf(sym_intern("x"), ov)) == 99);
  /* `@secret` starts with `@`: NOT directly inherited through meta */
  assert(vm_getf(sym_intern("@secret"), ov) == V_NIL);

  /* 1-node self-cycle stops via proto == cur and returns V_NIL */
  ObjTable* cyc = table_new_unrooted();
  Val cycv = MKPTR(cyc);
  vm_set_field(cyc, "@get", cycv);
  table_set_slot(&cycv, SYM_META, cycv, NULL, NULL, 0, 0);
  assert(vm_getf(sym_intern("missing"), cycv) == V_NIL);

  /* 2-node cycle > 16 hops throws caught error */
  ObjTable* cyc_a = table_new_unrooted();
  ObjTable* cyc_b = table_new_unrooted();
  Val av = MKPTR(cyc_a);
  Val bv = MKPTR(cyc_b);
  vm_set_field(cyc_a, "@get", bv);
  vm_set_field(cyc_b, "@get", av);
  table_set_slot(&av, SYM_META, av, NULL, NULL, 0, 0);
  CatchFrame cf;
  vm_catch_enter(&cf);
  int caught_depth = 0;
  g_err_quiet = 1;
  if (setjmp(cf.jb) == 0) {
    (void)vm_getf(sym_intern("missing"), av);
  } else {
    vm_catch_restore(&cf);
    caught_depth = 1;
  }
  vm_catch_leave(&cf);
  g_err_quiet = 0;
  assert(caught_depth == 1);

  /* Type check: int, str, nominal meta */
  Val ty_int = table_get(dot, sym_intern("int"));
  assert(vm_is_type(MKINT(7), ty_int, NULL, NULL, 0, 0, 0) == V_TRUE);
  assert(vm_is_type(val_mkdbl(1.5), ty_int, NULL, NULL, 0, 0, 0) == V_FALSE);
  Val ty_str = table_get(dot, sym_intern("str"));
  Val s = MKPTR(grow_from_str("abc", 3, NULL));
  assert(vm_check_type(s, ty_str, NULL, NULL, 0, 0, 0) == s);

  /* ObjGrow widening + NUL termination + vm_concat_fold */
  ObjGrow* g = grow_new(GK_EMPTY, 0, NULL, NULL);
  Val gv = MKPTR(g);
  grow_push_raw(gv, MKINT(10), NULL);
  assert((g->h.aux & 255) == GK_I32);
  grow_push_raw(gv, val_mkdbl(2.5), NULL);
  assert((g->h.aux & 255) == GK_F64);
  grow_push_raw(gv, V_NIL, NULL);
  assert((g->h.aux & 255) == GK_VAL);
  assert(g->len == 3);
  assert(val_todbl(grow_geti_raw(gv, MKINT(0), NULL)) == 10.0);
  assert(val_todbl(grow_geti_raw(gv, MKINT(1), NULL)) == 2.5);
  assert(grow_geti_raw(gv, MKINT(2), NULL) == V_NIL);

  ObjGrow* ug = grow_from_str("hi", 2, NULL);
  assert(strcmp((const char*)ug->data, "hi") == 0);
  Val cat = vm_concat_fold(MKPTR(ug), MKINT(42));
  assert(IS_PTR(cat) && strcmp((const char*)((ObjGrow*)AS_PTR(cat))->data, "hi42") == 0);
  grow_push_raw(MKPTR(ug), val_mkdbl(1.25), NULL);
  assert((ug->h.aux & 255) == GK_VAL); /* GK_U8 widens to GK_VAL on dbl */

  /* @io.write_file atomic round-trip + @io.read_file returning Result (Ok/Err) */
  ObjTable* io = (ObjTable*)AS_PTR(table_get(dot, FSYM_IO));
  Val ok_ctor = table_get(io, sym_intern("Ok"));
  Val err_ctor = table_get(io, sym_intern("Err"));
  ObjClosure* ok_chk = (ObjClosure*)AS_PTR(table_get(
      shape_meta(((ObjTable*)AS_PTR(ok_ctor))->h.aux), SYM_AT_CHECK));
  ObjClosure* err_chk = (ObjClosure*)AS_PTR(table_get(
      shape_meta(((ObjTable*)AS_PTR(err_ctor))->h.aux), SYM_AT_CHECK));
  ObjClosure* wclo = (ObjClosure*)AS_PTR(table_get(io, sym_intern("write_file")));
  ObjClosure* rclo = (ObjClosure*)AS_PTR(table_get(io, sym_intern("read_file")));
  Val pathv = MKPTR(grow_from_str("/tmp/quartz_test_rt_io.txt", 26, NULL));
  Val datav = MKPTR(grow_from_str("hello atomic io\n", 16, NULL));
  Val wa[2] = { pathv, datav };
  Val wres = vm_call_closure(wclo, wa, 2, NULL);
  Val wchk[2] = { ok_ctor, wres };
  assert(vm_call_closure(ok_chk, wchk, 2, NULL) == V_TRUE);
  Val rres = vm_call_closure(rclo, &pathv, 1, NULL);
  Val rchk[2] = { ok_ctor, rres };
  assert(vm_call_closure(ok_chk, rchk, 2, NULL) == V_TRUE);
  ObjClosure* unwr = (ObjClosure*)AS_PTR(vm_getf(sym_intern("unwrap"), rres));
  Val readv = vm_call_closure(unwr, &rres, 1, NULL);
  assert(IS_PTR(readv) && strcmp((const char*)((ObjGrow*)AS_PTR(readv))->data, "hello atomic io\n") == 0);
  remove("/tmp/quartz_test_rt_io.txt");

  Val badpath = MKPTR(grow_from_str("/nonexistent_qvm_dir/x.txt", 26, NULL));
  Val bres = vm_call_closure(rclo, &badpath, 1, NULL);
  Val echk[2] = { err_ctor, bres };
  assert(vm_call_closure(err_chk, echk, 2, NULL) == V_TRUE);
  ObjClosure* err_m = (ObjClosure*)AS_PTR(vm_getf(sym_intern("err"), bres));
  Val emsg = vm_call_closure(err_m, &bres, 1, NULL);
  assert(IS_PTR(emsg) && ((ObjGrow*)AS_PTR(emsg))->len > 0);
  printf("  [ok] proto_lookup + types + ObjGrow widen + Result atomic io\n");
}

static void test_unwind_and_ffi_deadlock_and_actor_cycles(ObjTable* dot) {
  /* 1. VmUnwind: verify UNW_MUTEX + t_cstk + GcRoots all unwind on vm_error */
  pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER;
  CatchFrame cf;
  vm_catch_enter(&cf);
  g_err_quiet = 1;
  if (setjmp(cf.jb) == 0) {
    pthread_mutex_lock(&mu);
    UnwindNode un = { .prev = t_unwind, .kind = UNW_MUTEX, .arg = &mu };
    t_unwind = &un;
    (void)cstk_alloc_slow(0, 64);
    vm_error("forced unwind test");
  } else {
    vm_catch_restore(&cf);
  }
  vm_catch_leave(&cf);
  g_err_quiet = 0;
  assert(pthread_mutex_trylock(&mu) == 0);
  pthread_mutex_unlock(&mu);

  /* 2. FFI g_ffi_mu error-path deadlock regression + C struct & c_fn test */
  ObjTable* act_ns = (ObjTable*)AS_PTR(table_get(dot, sym_intern("actor")));
  ObjClosure* c_open = (ObjClosure*)AS_PTR(table_get(act_ns, sym_intern("c_open")));
  ObjClosure* c_fn = (ObjClosure*)AS_PTR(table_get(act_ns, sym_intern("c_fn")));
  ObjClosure* c_def = (ObjClosure*)AS_PTR(table_get(act_ns, sym_intern("c_def_struct")));
  ObjClosure* c_new = (ObjClosure*)AS_PTR(table_get(act_ns, sym_intern("c_new_struct")));

  g_err_quiet = 1;
  for (int k = 0; k < 2; k++) {
    vm_catch_enter(&cf);
    int hit = 0;
    if (setjmp(cf.jb) == 0) {
      if (k == 0) {
        Val args[3] = { MKINT(0), MKPTR(grow_from_str("__no_sym_xyz__", 14, NULL)), MKPTR(grow_from_str("->v", 3, NULL)) };
        (void)vm_call_closure(c_fn, args, 3, NULL);
      } else {
        Val args[4] = { V_NIL, MKINT(8), MKINT(4), MKINT(99) };
        (void)vm_call_closure(c_def, args, 4, NULL);
      }
    } else {
      vm_catch_restore(&cf);
      hit = 1;
    }
    vm_catch_leave(&cf);
    assert(hit == 1);
  }
  g_err_quiet = 0;

  /* Immediately acquire FFI mutex again: must NOT deadlock */
  Val zero_open = V_NIL;
  Val hid = vm_call_closure(c_open, &zero_open, 1, NULL);
  assert(hid == MKINT(0));

  Val fn_args[3] = { MKINT(0), MKPTR(grow_from_str("strlen", 6, NULL)), MKPTR(grow_from_str("s->q", 4, NULL)) };
  Val slen_act = vm_call_closure(c_fn, fn_args, 3, NULL);
  Val str_arg = MKPTR(grow_from_str("quartzvm", 8, NULL));
  assert(AS_INT(vm_call_actor((ObjActor*)AS_PTR(slen_act), &str_arg, 1, NULL)) == 8);

  ObjTable* fspec = table_new_unrooted();
  vm_set_field(fspec, "name", MKPTR(grow_from_str("x", 1, NULL)));
  vm_set_field(fspec, "offset", MKINT(0));
  vm_set_field(fspec, "ctype", MKINT(CT_I32));
  ObjGrow* flist = grow_new(GK_VAL, 1, NULL, NULL);
  grow_push_raw(MKPTR(flist), MKPTR(fspec), NULL);
  Val dargs[4] = { V_NIL, MKINT(4), MKINT(4), MKPTR(flist) };
  Val cid = vm_call_closure(c_def, dargs, 4, NULL);
  Val cobj = vm_call_closure(c_new, &cid, 1, NULL);
  uint32_t sx = sym_intern("x");
  ObjGrow* cg = (ObjGrow*)AS_PTR(cobj);
  CStructMeta* cm = cstruct_by_aux(cg->h.aux);
  assert(cm != NULL && cstruct_set_field(cg, cm, sx, MKINT(777)) == 1);
  Val fv = V_NIL;
  assert(cstruct_get_field(cg, cm, sx, NULL, &fv) == 1 && AS_INT(fv) == 777);

  /* 3. Actor WireVal cycle detection + DAG + C API round-trip */
  ObjClosure* ab_self = (ObjClosure*)AS_PTR(table_get(act_ns, sym_intern("self")));
  ObjClosure* ab_send = (ObjClosure*)AS_PTR(table_get(act_ns, sym_intern("send")));
  ObjClosure* ab_recv = (ObjClosure*)AS_PTR(table_get(act_ns, sym_intern("recv")));
  Val me = vm_call_closure(ab_self, NULL, 0, NULL);

  ObjTable* cyc_t = table_new_unrooted();
  vm_set_field(cyc_t, "self", MKPTR(cyc_t));
  g_err_quiet = 1;
  vm_catch_enter(&cf);
  int caught_cyc = 0;
  if (setjmp(cf.jb) == 0) {
    Val sargs[2] = { me, MKPTR(cyc_t) };
    (void)vm_call_closure(ab_send, sargs, 2, NULL);
  } else {
    vm_catch_restore(&cf);
    caught_cyc = 1;
  }
  vm_catch_leave(&cf);
  g_err_quiet = 0;
  assert(caught_cyc == 1);

  /* Shared DAG must succeed! */
  ObjTable* leaf = table_new_unrooted();
  vm_set_field(leaf, "k", MKINT(55));
  ObjTable* dag = table_new_unrooted();
  vm_set_field(dag, "a", MKPTR(leaf));
  vm_set_field(dag, "b", MKPTR(leaf));
  Val dsend[2] = { me, MKPTR(dag) };
  vm_call_closure(ab_send, dsend, 2, NULL);
  Val dgot = vm_call_closure(ab_recv, NULL, 0, NULL);
  ObjTable* dgt = (ObjTable*)AS_PTR(dgot);
  assert(slot_of_tbl(dgt, 0) != V_NIL);
  assert(AS_INT(vm_getf(sym_intern("k"), vm_getf(sym_intern("a"), dgot))) == 55);
  assert(AS_INT(vm_getf(sym_intern("k"), vm_getf(sym_intern("b"), dgot))) == 55);

  /* tilevm_send_cstruct public C API round-trip */
  struct { int32_t a; double b; } cs_in = { 12, 3.5 };
  tilevm_send_cstruct(((ObjActor*)AS_PTR(me))->state, "a:i,b:d", &cs_in);
  Val got_cs = vm_call_closure(ab_recv, NULL, 0, NULL);
  assert(AS_INT(vm_getf(sym_intern("a"), got_cs)) == 12);
  assert(val_todbl(vm_getf(sym_intern("b"), got_cs)) == 3.5);
  printf("  [ok] VmUnwind + FFI deadlock regression + WireVal cycle/DAG + tilevm_send_cstruct\n");
}

int main(void) {
  printf("Phase 2 test_rt starting...\n");
  g_hook_call = dummy_hook_call;
  gc_init();
  symtab_init();
  bc_init();

  ObjTable* dot = types_init(NULL);
  control_init(dot);
  io_init(dot);
  ffi_init(dot);
  assert(dot != NULL);

  Program dummy_prog = {0};
  dummy_prog.nglobals = 1;
  g_globals[0] = MKPTR(dot);
  g_prog = &dummy_prog;

  test_symtab();
  test_gc_and_sstack();
  test_shapes();
  test_proto_types_grow_io(dot);
  test_unwind_and_ffi_deadlock_and_actor_cycles(dot);
  printf("Phase 2 test_rt: ALL PASSED!\n");
  return 0;
}
