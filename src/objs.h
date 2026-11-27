/* objs.h — layouts shared by the runtime and the stencils (must stay ABI-identical). */
#ifndef TILEVM_OBJS_H
#define TILEVM_OBJS_H
#include <stdint.h>

typedef uint64_t Val;

#define VM_CC       __attribute__((preserve_none))
#define VM_MUSTTAIL __attribute__((musttail))
#define VM_COLD     __attribute__((noinline, cold))
#define TLS_LE      __thread __attribute__((tls_model("local-exec")))

/* 12 GPR arguments (the x86-64 preserve_none limit) + the double bank f0..f7 in xmm0..7. */
#define NFREGS 8
#define VM_FARGS double f0, double f1, double f2, double f3, double f4, double f5, double f6, double f7
#define VM_FPASS f0, f1, f2, f3, f4, f5, f6, f7
#define VM_ARGS Val* fp, Val r0, Val r1, Val r2, Val r3, Val r4, Val r5, \
                Val r6, Val r7, Val t0, Val t1, Val t2, VM_FARGS
#define VM_PASS fp, r0, r1, r2, r3, r4, r5, r6, r7, t0, t1, t2, VM_FPASS
typedef struct GcRoots {
    Val*            regs;
    uint32_t        mask;
    Val*            fp;
    uint32_t        extent;
    uint32_t        rawmask;
    struct GcRoots* prev;
} GcRoots;
typedef Val (VM_CC *VmFunc)(VM_ARGS);
typedef Val (*BuiltinFn)(Val* args, int nargs, GcRoots* roots);

/* Interpreter tier (SPEC §15): same templates, compiled as threaded handlers.
   ip needs a register, so r7 lives in memory (g_r7): fp, ip, r0..r6, t0..t2 = 12. */
#define VM_IARGS Val* fp, const uint64_t* ip, Val r0, Val r1, Val r2, Val r3, Val r4, Val r5, \
                 Val r6, Val t0, Val t1, Val t2, VM_FARGS
#define VM_IPASS fp, ip, r0, r1, r2, r3, r4, r5, r6, t0, t1, t2, VM_FPASS
typedef Val (VM_CC *IFunc)(VM_IARGS);
extern TLS_LE Val g_r7;
/* `jmp *(ip)`: Clang cannot emit an indirect tail call with 12 pinned arguments,
   so every handler tail-calls this one-instruction thunk directly. */
Val VM_CC vm_dispatch(VM_IARGS);
/* `jmp *%rax` (t2): indirect tail-call thunk for Tier-0 TAILCALL_DYN (same reason as vm_dispatch). */
Val VM_CC vm_tailcall_dyn(VM_ARGS);

#define NREGS 11        /* r0..r7, t0..t2 */
#define REG_T0 8

/* ---- NaN-boxing (SPEC §3) ---- */
#define TAG_OF(v)   ((uint64_t)(v) >> 48)
#define TAG_SPECIAL 0x7FF9u
#define TAG_INT     0x7FFAu
#define TAG_CPTR    0x7FFBu
#define TAG_PTR     0xFFFCu
#define V_NIL       0x7FF9000000000000ull
#define V_FALSE     0x7FF9000000000001ull
#define V_TRUE      0x7FF9000000000002ull
#define V_INTBASE   0x7FFA000000000000ull
#define V_CPTRBASE  0x7FFB000000000000ull
#define V_PTRBASE   0xFFFC000000000000ull
#define PTR_MASK    0x0000FFFFFFFFFFFFull
#define CANON_NAN   0x7FF8000000000000ull
#define SIGN_BIT    0x8000000000000000ull

#define MKINT(i)    (V_INTBASE | (uint32_t)(int32_t)(i))
#define MKCPTR(p)   (V_CPTRBASE | ((uint64_t)(uintptr_t)(p) & PTR_MASK))
#define MKPTR(p)    (V_PTRBASE | (uint64_t)(uintptr_t)(p))
#define MKBOOL(c)   (V_FALSE + (uint64_t)((c) != 0))
#define AS_INT(v)   ((int32_t)(uint32_t)(v))
#define AS_CPTR(v)  ((void*)(uintptr_t)((v) & PTR_MASK))
#define AS_PTR(v)   ((void*)(uintptr_t)((v) & PTR_MASK))
#define IS_INT(v)   (TAG_OF(v) == TAG_INT)
#define IS_CPTR(v)  (TAG_OF(v) == TAG_CPTR)
#define IS_PTR(v)   (TAG_OF(v) == TAG_PTR)
/* Doubles: any other bit pattern. NaNs are 0x7FF8000000000000 (canonical, from the
   runtime) or 0xFFF8... (SSE default NaN / negation); neither collides with a tag. */
#define IS_DBL(v)   (TAG_OF(v) != TAG_SPECIAL && TAG_OF(v) != TAG_INT && TAG_OF(v) != TAG_CPTR && TAG_OF(v) != TAG_PTR)
#define IS_FALSY(v) ((v) == V_NIL || (v) == V_FALSE)

/* The symbolic VM's words (PE.md §3, §9.1): an ordinary Val is known; two tags no value uses mark the rest.
   Unknown: its value exists only at runtime, in a residual location (payload: 0 = the register, stack slot or
   local the word sits in; 1 + L = residue local L; SYM_RETS + k = the runtime rets[k]).
   Virtual: an object that exists only in the evaluator's records (payload: the record). */
#define SYM_TAG_U   0x7FFCu
#define SYM_TAG_V   0x7FFDu
#define SYM_RETS    0x10000u
#define SYM_IS_U(v) (TAG_OF(v) == SYM_TAG_U)
#define SYM_IS_V(v) (TAG_OF(v) == SYM_TAG_V)
#define SYM_U(loc)  (((Val)SYM_TAG_U << 48) | (Val)(loc))
#define SYM_V(n)    (((Val)SYM_TAG_V << 48) | (Val)(n))
#define SYM_PAYLOAD(v) ((uint32_t)((v) & 0xFFFFFFFFu))

/* int -> double. `cvtsi2sd` writes only the low half of its register, so it waits for whatever last wrote
   the register: zero it first, as compilers do. Clang omits that in stencils: there the register comes in
   as a parameter, assumed long computed, when in stitched code the previous stencil has just written it. */
static inline double i2d(int32_t i) {
#if defined(__x86_64__)
    if (__builtin_constant_p(i)) return (double)i;
    double d;
    __asm__("xorps %0, %0\n\tcvtsi2sdl %1, %0" : "=&x"(d) : "r"(i));
    return d;
#else
    return (double)i;
#endif
}

static inline double val_todbl(Val v) {
    if (IS_INT(v)) return i2d(AS_INT(v));
    double d; __builtin_memcpy(&d, &v, 8); return d;
}
static inline Val val_mkdbl(double d) {
    Val v; __builtin_memcpy(&v, &d, 8);
    if (d != d) v = CANON_NAN;
    return v;
}

/* ---- Heap objects (SPEC §9) ---- */
enum { OBJ_CLOSURE = 1, OBJ_TABLE = 2, OBJ_ARRAY = 3, OBJ_GROW = 4, OBJ_RAW = 5, OBJ_ACTOR = 6 };
enum { GK_EMPTY = 0, GK_U8 = 1, GK_I32 = 2, GK_F64 = 3, GK_VAL = 4, GK_RAW = 5, GK_CARRAY = 6 };
enum { ACT_VM = 0, ACT_CFN = 1, ACT_CSTRUCT = 2 };
enum { FFI_NONE = 0, FFI_D_D = 1, FFI_DD_D = 2, FFI_I_I = 3, FFI_II_I = 4, FFI_G_D = 5, FFI_GI_D = 6 };
enum {
    CT_VOID = 0, CT_BOOL = 1,
    CT_I8 = 2, CT_U8 = 3, CT_I16 = 4, CT_U16 = 5,
    CT_I32 = 6, CT_U32 = 7, CT_I64 = 8, CT_U64 = 9,
    CT_F32 = 10, CT_F64 = 11,
    CT_CPTR = 12, CT_CSTR = 13, CT_GROW = 14, CT_ACTOR = 15, CT_STRUCT = 16
};
enum { OF_LARGE = 1, OF_IMMORTAL = 2 };

typedef struct ObjHeader { uint8_t type, mark, flags, _pad; uint32_t aux; } ObjHeader;
/* set type and aux in one store, keeping the allocator's flags (OF_LARGE, OF_IMMORTAL) */
#define OBJ_INIT(hp, ty, ax) (*(uint64_t*)(hp) = (uint64_t)(ty) | ((uint64_t)(hp)->flags << 16) | ((uint64_t)(uint32_t)(ax) << 32))
typedef struct ObjArray  { ObjHeader h; Val v[]; } ObjArray;          /* aux = capacity */
typedef struct ObjRaw    { ObjHeader h; uint8_t data[]; } ObjRaw;     /* aux = byte capacity */
typedef struct ObjTable  { ObjHeader h; ObjArray* ext; Val slot[8]; } ObjTable; /* aux = shape id */
struct Proto;
typedef struct ObjClosure { ObjHeader h; struct Proto* proto; Val upv[]; } ObjClosure; /* aux = nupv */
typedef struct ObjGrow {
    ObjHeader  h;       /* aux = GK_EMPTY | GK_U8 | GK_I32 | GK_F64 | GK_VAL */
    ObjTable*  meta;    /* optional @meta table */
    void*      data;    /* contiguous elements (ObjRaw.data or ObjArray.v) */
    uint32_t   len;     /* element count */
    uint32_t   cap;     /* element capacity */
    ObjHeader* buf;     /* backing Immix ObjRaw* or ObjArray* */
} ObjGrow;
typedef struct ObjActor {
    ObjHeader  h;       /* aux = ACT_VM | ACT_CFN | ACT_CSTRUCT */
    uint8_t    sig_id;  /* FFI_* fast signature ID for JIT erasure */
    uint8_t    nargs;   /* C function arity */
    uint16_t   _pad;
    void*      fn;      /* C function pointer (ACT_CFN / ACT_CSTRUCT) */
    void*      state;   /* ActorBox* or CStructSpec* or CFnSpec* */
} ObjActor;

#define TABLE_INLINE 8
#define TABLE_SIZE   ((uint32_t)sizeof(ObjTable))   /* 80 */
#define GROW_SIZE    ((uint32_t)sizeof(ObjGrow))    /* 40 */
#define ACTOR_SIZE   ((uint32_t)sizeof(ObjActor))   /* 32 */
#define CLOSURE_SIZE(n) ((uint32_t)(sizeof(ObjClosure) + sizeof(Val) * (uint32_t)(n)))
#define RAW_SIZE(n)     ((uint32_t)(sizeof(ObjRaw) + (uint32_t)(n)))

/* The return address lives on the native stack (VM calls are real call/ret, SPEC §8). */
typedef struct CallFrame {
    Val*               fp;       /* caller fp */
    struct ObjClosure* closure;  /* callee */
} CallFrame;

/* Prefix of struct Proto that stencils may read. */
typedef struct ProtoHead {
    void*   entry;   /* generic entry (all args DYN): code or stub */
    uint8_t nargs;
} ProtoHead;

typedef struct VmGlobals {
    CallFrame* cf;
    CallFrame* cf_limit;
    Val*       stack_limit;
    void*      pending_stub;
    void*      jmp;          /* target for JIT-emitted `jmp qword [g_vm.jmp]` */
    uint32_t   nrets;        /* return count from last RET_N (0..8) */
    uint32_t   shape_epoch;  /* bumped on non-fresh table shape / grow kind change */
    Val        rets[8];      /* extra return values rets[1..nrets-1] */
} VmGlobals;

typedef struct AllocState { uint8_t* cur; uint8_t* limit; } AllocState;

/* Runtime symbols visible to stencils. */
extern TLS_LE VmGlobals  g_vm;
extern TLS_LE AllocState g_alloc;
/* scope stacks S0, S1 (GC.md): bump allocation that never collects; the slow path moves to the next slab */
extern TLS_LE AllocState g_sstk[2];
extern int               gc_audit;
__attribute__((preserve_all)) void* vm_salloc(uint32_t k, uint32_t size);
void vm_sexit_audit(uint32_t k, uint8_t* saved);
extern TLS_LE uint8_t    g_is_actor;
__attribute__((noreturn)) void vm_error_actor_global(void);
Val  VM_CC vm_resolve_tramp(VM_ARGS);
/* the symbolic VM's runtime (sym.c): a handler's emit path; returns where to continue */
const uint64_t* sym_rt(Val* regs, Val* fp, const uint64_t* ip);
void* sym_rt_k(Val* regs, Val* fp, uintptr_t here);
Val  VM_CC vm_sym_jmp(VM_ARGS);
Val  vm_prim2(int p, Val a, Val b);    /* generated: dyn binding time */
Val  vm_prim1(int p, Val a);
Val  vm_prim2_m(int p, Val a, Val b, Val* regs, Val* fp, uint32_t extent, uint32_t mask, uint32_t rawmask);
Val  vm_prim1_m(int p, Val a, Val* regs, Val* fp, uint32_t extent, uint32_t mask, uint32_t rawmask);
void* jit_resolve(void* stub, Val* regs, Val* fp);
Val  vm_getf(uint32_t sym, Val o);
Val  vm_getf_m(uint32_t sym, Val o, Val* regs, Val* fp, uint32_t extent, uint32_t mask, uint32_t rawmask);
/* mask: registers holding boxed values (roots); rawmask: registers holding raw object pointers. */
void vm_setf(uint32_t sym, Val* regs, uint32_t oi, uint32_t si, Val* fp, uint32_t extent, uint32_t mask, uint32_t rawmask);
void vm_setu(uint32_t idx, Val clo, Val v);
Val  vm_call_meta(uint32_t nargs, Val callee, Val* regs, Val* fp, uint32_t extent, uint32_t mask, uint32_t rawmask);
void* vm_alloc_slow(uint32_t size, Val* regs, Val* fp, uint32_t extent, uint32_t mask, uint32_t rawmask);
void vm_print(Val v);
void vm_print_m(Val v, Val* regs, Val* fp, uint32_t extent, uint32_t mask, uint32_t rawmask);
Val  vm_concat_fold(Val a, Val b);
__attribute__((noreturn)) void vm_error_stack(void);
__attribute__((noreturn)) void vm_error_type(void);
__attribute__((noreturn)) void vm_error_bounds(void);
Val  vm_grow_geti(Val g, Val idx, Val* regs, Val* fp, uint32_t extent, uint32_t mask, uint32_t rawmask);
void vm_grow_seti(Val* regs, uint32_t gi, uint32_t ii, uint32_t vi, Val* fp, uint32_t extent, uint32_t mask, uint32_t rawmask);
void vm_grow_push(Val* regs, uint32_t gi, uint32_t vi, Val* fp, uint32_t extent, uint32_t mask, uint32_t rawmask);
void vm_grow_push_slow(ObjGrow* g, Val v, Val* regs, Val* fp, uint32_t extent, uint32_t mask, uint32_t rawmask);
Val  vm_cstruct_call(ObjActor* act, Val msg, Val* regs, Val* fp, uint32_t extent, uint32_t mask, uint32_t rawmask);
Val  vm_check_type(Val v, Val ty, Val* regs, Val* fp, uint32_t extent, uint32_t mask, uint32_t rawmask);
Val  vm_is_type(Val v, Val ty, Val* regs, Val* fp, uint32_t extent, uint32_t mask, uint32_t rawmask);
Val  vm_iter_init(Val v, Val* regs, Val* fp, uint32_t extent, uint32_t mask, uint32_t rawmask);


#endif
