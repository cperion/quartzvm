/* vm.h — runtime internals for tilevm. */
#ifndef TILEVM_VM_H
#define TILEVM_VM_H
#include "objs.h"
#include <stddef.h>
#include <stdio.h>
#include <setjmp.h>

/* ---- Wordcode (SPEC §4): opcode table generated from gen/semantics.lua ---- */
enum { ARG_N, ARG_U, ARG_I, ARG_J };
enum { TG_NONE = 0, TG_INT, TG_DBL, TG_NIL, TG_BOOL, TG_CLOSURE, TG_TABLE, TG_GROW, TG_ACTOR, TG_CPTR };
#include "sem_gen.h"

typedef struct { int op; int k; int32_t a; int len; } Ins;  /* op = base opcode, k = bank */
extern uint8_t bc_base[256];
void bc_init(void);
static inline Ins bc_decode(const uint16_t* code, uint32_t pc) {
    Ins in; uint16_t w = code[pc]; int ext = -1; in.len = 1;
    if ((w >> 8) == BC_EXT) { ext = w & 0xFF; w = code[pc + 1]; in.len = 2; }
    int op = w >> 8; in.op = bc_base[op]; in.k = op - in.op;
    int kind = bc_info[in.op].kind; uint32_t raw = w & 0xFF;
    if (ext >= 0) { uint32_t v = ((uint32_t)ext << 8) | raw; in.a = (kind == ARG_I || kind == ARG_J) ? (int16_t)v : (int32_t)v; }
    else in.a = (kind == ARG_I || kind == ARG_J) ? (int8_t)raw : (int32_t)raw;
    return in;
}

/* ---- Program ---- */
typedef struct Proto {
    void*    entry;          /* ProtoHead prefix: generic entry */
    uint8_t  nargs;
    uint8_t  nlocals;
    uint8_t  nupv;           /* number of upvalues captured by closures of this proto */
    uint8_t  wmask;          /* registers the function writes (inline saves, SPEC §8) */
    uint16_t id;
    char     name[40];
    uint16_t* code; uint32_t ncode;
    uint8_t*  depth;         /* scratch depth before pc; 0xFF = not an instruction start */
    uint8_t*  leader;        /* 1 = branch target */
    uint8_t*  nver;          /* compiled versions + continuations per pc */
    uint8_t*  live;          /* registers live before pc (read later on some path), from the verifier */
    uint8_t*  ret_live;      /* multi-return liveness before pc: bit 0 = nrets, bits 1..7 = rets[1..7] */
    uint8_t   shape_pure;    /* never changes a shape: no SETF, calls only shape-pure functions statically */
    uint8_t   mutates_upv;   /* 1: executes SETU on a non-fresh closure */
    Val*      consts; uint32_t nconsts;   /* per-proto constant pool (SPEC §2) */
    ObjClosure* closure;
    BuiltinFn cfunc;         /* non-NULL: built-in C function */
    uint8_t   vararg;        /* 1: the last parameter receives the extra arguments as a list (SPEC §17.1) */
    uint8_t   over;          /* > 0: this many parameters past the 7th arrive as a list in the 8th (SPEC §17.5.1) */
    const char* src_file;    /* source filename (if known) */
    uint32_t    src_line;    /* definition line (if known) */
    struct SymCode* sym;     /* threaded for the symbolic VM (svm_thread_sym), or NULL */
    uint8_t   pure;          /* a builtin that acts on no world: the evaluator may run it (PE.md §12) */
} Proto;

/* A proto threaded into the symbolic VM's handlers (PE.md §9.2): a leader word (the evaluator's join point)
   before each branch target, then each instruction as its symbolic handler and operands. */
enum { SYMC_LEADER = 0x80000000u };
typedef struct SymCode {
    uint64_t* code;      /* threaded words; the entry is at 0 */
    uint32_t  n;
    uint32_t* at;        /* pc -> word of its leader (or of its handler); ~0u if not an instruction */
    uint32_t* rev;       /* word -> pc + 1 for a handler word, (pc + 1) | SYMC_LEADER for a leader word, else 0 */
    int16_t*  hid;       /* pc -> its handler id */
    uint8_t*  hdr;       /* pc -> 1 if a backward branch targets it (a loop header) */
} SymCode;

/* ---- Meta symbols: always interned at IDs 0..SYM__META_COUNT-1 (matches PRIM_* order) ---- */
enum {
    SYM_META = 0,
    SYM_AT_ADD, SYM_AT_SUB, SYM_AT_MUL, SYM_AT_DIV,
    SYM_AT_LT, SYM_AT_LE, SYM_AT_GT, SYM_AT_GE, SYM_AT_EQ, SYM_AT_NE,
    SYM_AT_NEG, SYM_AT_GET, SYM_AT_SET, SYM_AT_CALL, SYM_AT_CONCAT, SYM_AT_STR, SYM_AT_CHECK, SYM_AT_ITER,
    SYM_AT_MOD, SYM_AT_BAND, SYM_AT_BOR, SYM_AT_BXOR, SYM_AT_SHL, SYM_AT_SHR, SYM_AT_BNOT,
    SYM_AT_NOT, SYM_AT_AND, SYM_AT_OR,
    SYM__META_COUNT
};
static inline uint32_t sym_of_prim(int p) {
    if (p == PRIM_CONCAT) return SYM_AT_CONCAT;
    if (p == PRIM_NOT)    return SYM_AT_NOT;
    if (p >= PRIM_MOD)    return (uint32_t)(SYM_AT_MOD + (p - PRIM_MOD));
    return (uint32_t)(SYM_AT_ADD + p);
}

#define MAX_GLOBALS 65536
typedef struct Program {
    Proto**  protos; int nprotos;
    char**   gnames; uint8_t* gconst; uint32_t nglobals;
    char**   syms; uint32_t nsyms;
    Proto*   entry;
    uint8_t  has_meta;
    uint8_t  has_meta_root;
    uint8_t  upv_immutable;  /* 1: every SETU in the program only initializes a fresh unescaped NEWCLO */
    uint8_t  has_vararg;     /* some function is variadic: the JIT routes dynamic calls through the generic call */
} Program;

extern Val       g_globals[MAX_GLOBALS];
extern Program*  g_prog;

/* asm.c */
typedef struct PbItem { int op; int32_t a; int kind; int lbl; int is_long; uint32_t pos; } PbItem;
void     pb_layout(PbItem* items, int nitems, const int* lbl_item, int nlbl, uint16_t** out_code, uint32_t* out_ncode);
Program* asm_load(const char* path);   /* assemble + verify a .qasm file; exits on error */
int vm_pack_varargs(Proto* q, Val* regs, int nargs);   /* a call to q with nargs arguments in regs: the count q takes */
GcRoots* gc_roots_mark(void);                          /* unwinding (@.scope): the GC root chain at a catch point */
void     gc_roots_reset(GcRoots* p);
Proto*   asm_register_proto(Proto* p); /* register + verify + attach runtime bytecode proto */
int      asm_fn_reopen(Proto* p);
Proto*   asm_fn_proto(int fid);
int      asm_fn_of(Proto* p);
int      asm_fn_nconsts(int fid);
Val      asm_fn_const_at(int fid, int i);
int      asm_fn_uses_global(int fid, uint32_t g);
void     asm_drop_proto(Proto* p);      /* rebuild an assembled proto's function (relinked by asm_fn_finish) */
int      asm_fn_mark(int fid);
void     asm_fn_rewind(int fid, int mark);
/* Incremental & direct binary assembly (lang.c): */
void     asm_begin(const char* path);                      /* the program and its meta root */
uint32_t asm_global(const char* name);                     /* declare a mutable global */
Proto*   asm_shell(const char* name, int nargs, int nupv); /* a function's proto before its code */
int      asm_fn_open(const char* name, int nargs, int nupv, int vararg, int over);
void     asm_fn_op(int fid, int op, int32_t a);
void     asm_fn_opr(int fid, int op, int reg, int32_t a);
void     asm_fn_jmp(int fid, int op, int lbl);
void     asm_fn_bind(int fid, int lbl);
uint32_t asm_fn_const_val(int fid, Val v);
uint32_t asm_fn_const_fn(int fid, const char* name);
Proto*   asm_fn_finish(int fid, int nlocals);
void     asm_dump(Program* prog, FILE* out);               /* disassemble verified Program to valid .qasm */
Proto*   asm_text(const char* text);                       /* assemble `func … end` blocks now */
Program* asm_finish(const char* entry);

/* shape.c */
#define FT_ANY 0                /* field tag: any value (otherwise a TG_* tag) */
/* Quartz (.qz, lang.c): compile, partially evaluating and residualizing into wordcode.
   qasm: also print the residual assembly text. */
extern int  lang_nope;
Program* lang_load(const char* path, FILE* qasm);
uint32_t shape_child(uint32_t shape, uint32_t sym, int tag);
int      shape_find(uint32_t shape, uint32_t sym);
int      shape_field_tag(uint32_t shape, int idx);
uint32_t shape_widen(uint32_t shape, int idx);
uint32_t shape_store(uint32_t shape, int idx, int vtag);
uint32_t shape_child_v(uint32_t shape, uint32_t sym, Val v);      /* constant fields (SPEC §9.1) */
uint32_t shape_store_v(uint32_t shape, int idx, Val v);
int      shape_field_const(uint32_t shape, int idx, Val* out);
ObjTable* shape_meta(uint32_t shape);
uint32_t shape_set_meta(uint32_t shape, ObjTable* meta);
uint32_t shape_nfields(uint32_t shape);
uint32_t shape_field_sym(uint32_t shape, int idx);
uint32_t shape_count(void);
void     shape_trace(void (*visit)(Val v));

/* value.c */
extern __thread jmp_buf* g_errjmp;
extern __thread int g_err_quiet;
typedef Val (*HookCallFn)(ObjClosure* clo, const Val* args, int nargs, Val* fp, uint32_t extent);
extern HookCallFn g_hook_call;
__attribute__((noreturn, format(printf, 1, 2))) void vm_error(const char* fmt, ...);
const char* val_type_name(Val v);
void vm_format(Val v, char* buf, size_t n);
int  val_tag(Val v);            /* TG_* */
Val  table_get(ObjTable* t, uint32_t sym);
Val  vm_getf(uint32_t sym, Val o);
void table_set_slot(Val* objslot, uint32_t sym, Val v, Val* regs, Val* fp, uint32_t extent, uint32_t mask);
void table_set_raw(Val* objslot, uint32_t sym, Val v, GcRoots* roots);
ObjClosure* closure_new(Proto* p);
ObjClosure* closure_new_upv(Proto* p);
ObjTable*   table_new_unrooted(void);
Val         vm_call_closure(ObjClosure* h, const Val* args, int nargs, GcRoots* roots);
int         vm_vals_eq(Val a, Val b, GcRoots* roots);

/* grow.c + first-class type values + union */
enum { TY_VAL = 0, TY_INT = 1, TY_DBL = 2, TY_NIL = 3, TY_BOOL = 4, TY_FN = 5, TY_TABLE = 6, TY_GROW = 7, TY_ACTOR = 8, TY_STR = 9, TY_VOID = 10, TY_CPTR = 11 };
extern ObjTable* g_string_meta;
extern ObjTable* g_grow_ns;
extern ObjTable* g_type_meta;
extern ObjTable* g_arrow_meta;
extern ObjTable* g_union_meta;
extern ObjTable* g_meta_type;
extern ObjTable* g_meta_named_meta;
extern ObjClosure* g_meta_clear_clo;
Val       gb_push_fn(Val* a, int n, GcRoots* roots);
int       type_prim_id(Val ty);   /* >= 0 if ty is a primitive type value, -1 otherwise */
int       type_matches_fast(Val v, Val ty);
uint32_t  type_table_to_shape(ObjTable* t);
Val       vm_union_fn(Val* a, int n, GcRoots* roots);
ObjGrow*  grow_new(uint8_t kind, uint32_t cap, ObjTable* meta, GcRoots* roots);
ObjGrow*  grow_from_str(const char* s, uint32_t len, GcRoots* roots);
Val       grow_geti_raw(Val g, Val idx, GcRoots* roots);
void      grow_seti_raw(Val g, Val idx, Val v, GcRoots* roots);
void      grow_push_raw(Val g, Val v, GcRoots* roots);
ObjTable* grow_init(void);
ObjTable* meta_init(void);
void      vm_set_args(int argc, char** argv);
Proto*    grow_iter_proto(void);

/* actor.c */
typedef struct CFnSpec {
    uint8_t nargs;
    uint8_t ret;
    uint8_t ngpr;
    uint8_t nxmm;
    uint8_t jit_ok;
    uint8_t args[8];
} CFnSpec;
typedef struct CField {
    uint32_t  sym;
    uint32_t  offset;
    uint8_t   ctype;
    uint8_t   _pad[3];
    uint32_t  sub_cid;
} CField;
typedef struct CStructMeta {
    uint32_t  cid;
    uint32_t  size;
    uint32_t  align;
    uint32_t  nfields;
    ObjTable* meta;
    CField*   fields;
} CStructMeta;
extern int g_multithreaded;
ObjTable*    actor_init(void);
ObjActor*    actor_by_aux(uint32_t aux);
CStructMeta* cstruct_by_aux(uint32_t aux);
int          cstruct_get_field(ObjGrow* g, CStructMeta* cs, uint32_t sym, GcRoots* roots, Val* out);
int          cstruct_set_field(ObjGrow* g, CStructMeta* cs, uint32_t sym, Val v);
Val          cstruct_elem_get(ObjGrow* g, int32_t idx, GcRoots* roots);
void         cstruct_elem_set(ObjGrow* g, int32_t idx, Val v);
Val       vm_extern_fn(Val* a, int n, GcRoots* roots);
Val       vm_extern_path_fn(Val* a, int n, GcRoots* roots);
ObjTable* vm_extern_init(void);
Val       vm_call_actor(ObjActor* act, const Val* args, int nargs, GcRoots* roots);

/* gc.c */
#define DATA_STACK_SLOTS (1u << 20)
#define CALL_STACK_DEPTH (1u << 16)
extern Val       data_stack[DATA_STACK_SLOTS];
extern CallFrame call_stack[CALL_STACK_DEPTH];
extern __thread Val*       t_data_stack;
extern __thread CallFrame* t_call_stack;
void  gc_init(void);
void  gc_set_loading(int v);
void     gc_immortal_begin(void);               /* nests; allocations until _end are immortal */
void     gc_immortal_end(void);
void  gc_thread_init(void);
void  gc_thread_destroy(void);
void* gc_alloc(uint32_t size, GcRoots* roots);   /* roots == NULL: never collects */
void  gc_collect(GcRoots* roots);
int   gc_due(void);
typedef void (*GcVisitFn)(Val);
extern void (*g_gc_extra_roots)(GcVisitFn);
void  gc_push_roots(GcRoots* r);
void  gc_pop_roots(void);
void  gc_clear_roots(void);
extern int  gc_enabled, gc_stress, gc_audit;
void  gc_sstack_mark(uint8_t** out);
void  gc_sstack_reset(uint8_t** saved);
typedef struct { uint64_t collections, bytes_alloc, blocks, max_blocks, large; } GcStats;
extern GcStats gc_stats;

/* svm.c — the stack VM's loader (handlers in svm_gen.c, generated from gen/semantics.qz) */
extern int svm_on;
void* svm_thread(Proto* p);
SymCode* svm_thread_sym(Proto* p);
void  svm_load(Program* p);

/* jit.c / runtime.c / micro.c */
extern int jit_nofacts;
extern int jit_nosuper;
extern int jit_profile;
extern int jit_trace;
extern int jit_tier;            /* 0 = copy-and-patch, 1 = interpreter (same micro-op program) */
extern int jit_ready;           /* 1 after jit_init() */
void jit_init(void);
void jit_load(Program* p);
void jit_attach_proto(Proto* q);
Val  jit_run(Program* p);
Val  jit_run_closure(ObjClosure* clo, const Val* args, int nargs);
void jit_print_stats(FILE* f);
void jit_print_profile(FILE* f);
void jit_dump(const char* path);
typedef struct { uint8_t* p; uint8_t kind, sym, is_jmp; int32_t add; uint8_t* insn; uint8_t* insn_end; } Site;
uint8_t* jit_emit_raw(int force_interp, int id, const uint64_t hv[8], Site* target_site, Site* bail_site);
int      jit_inline_frames(const void* sp, const Proto** out, int max);

/* micro.c */
ObjTable* micro_init(void);
void      micro_load_builtins(void);
ObjClosure* vm_mk_builtin(const char* name, int nargs, BuiltinFn fn, int pure);
/* sym.c — the symbolic VM's runtime: level-1 partial evaluation of a program (PE.md) */
void  sym_run(Program* prog);
void  sym_run_chunk(Proto* entry);
void* sym_nl_save(void);
void  sym_nl_restore(void* p);
void* vm_nl_mark(void);
void  vm_nl_reset(void* p);
void        vm_set_field(ObjTable* t, const char* name, Val v);
uint32_t  asm_intern_sym(const char* s);
Val       asm_sym_str(uint32_t sym);

#endif
