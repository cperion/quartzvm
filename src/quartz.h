/* quartz.h — public C API for hosting Quartz in a C program.
 *
 * Link with build/libquartz.a (front end + VM: loads .qz source) or build/libqvm.a (VM only: loads .qasm
 * produced by `quartz emit`), plus -lm -pthread -ldl.
 *
 *   qz_vm *vm = qz_open(argc, argv);
 *   if (qz_load_file(vm, "json2csv.qz") != QZ_OK) die(qz_error(vm));
 *   qz_val *in = qz_string(json, json_len), *out = NULL;
 *   if (qz_call(vm, "json_to_csv", &in, 1, &out) == QZ_OK) {
 *     size_t n; const char *csv = qz_to_str(out, &n); fwrite(csv, 1, n, stdout);
 *   }
 *   qz_free(out); qz_free(in); qz_close(vm);
 *
 * Rules:
 *   - A program's API is the value of its top level: end the .qz file with a table of the functions to
 *     expose (`def .json_to_csv end`, DESIGN.md §7). qz_call finds names there.
 *   - One VM and one loaded program per process; call it from the thread that opened it. For concurrency,
 *     use Quartz actors (and src/tilevm_actor.h to feed them from C threads).
 *   - Values are copied in and out: a qz_val never points into the Quartz heap. Each qz_val you create or
 *     receive is yours to qz_free; items from qz_at / qz_field are borrowed from their parent.
 *   - Errors (a Quartz `@error`, a type check, a compile error) come back as QZ_ERR with the message in
 *     qz_error(); the VM stays usable.
 */
#ifndef QUARTZ_H
#define QUARTZ_H
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct qz_vm qz_vm;
typedef struct qz_val qz_val;

enum { QZ_OK = 0, QZ_ERR = 1, QZ_EBUSY = 2 /* called from inside a running call */ };

enum {
  QZ_NIL = 0, QZ_BOOL = 1, QZ_INT = 2, QZ_DBL = 3,
  QZ_STR = 4,    /* a string (bytes, not NUL-terminated) */
  QZ_BYTES = 5,  /* a raw grow(u8) */
  QZ_F64S = 6,   /* a grow(f64) */
  QZ_I32S = 7,   /* a grow(i32) */
  QZ_LIST = 8,   /* a grow of values */
  QZ_TABLE = 9,  /* a table (fields in order) */
  QZ_OTHER = 10
};

/* ── the VM ── */
qz_vm      *qz_open(int argc, char **argv);   /* argv becomes @sys.args; NULL if already open */
void        qz_close(qz_vm *vm);              /* flushes output; no call is accepted afterwards */
const char *qz_error(qz_vm *vm);              /* the last error message */

int qz_load_file(qz_vm *vm, const char *path);   /* .qz source, runs its top level (libquartz only) */
int qz_load_qasm(qz_vm *vm, const char *path);   /* .qasm from `quartz emit`, runs its top level */

/* Call the function `name` from the program's API with `nargs` (0..8) arguments. On QZ_OK, *out (if out
 * is not NULL) receives the result, which the caller frees. The arguments stay owned by the caller. */
int qz_call(qz_vm *vm, const char *name, qz_val *const *args, int nargs, qz_val **out);

/* ── building values (each is the caller's to qz_free, unless passed to qz_list) ── */
qz_val *qz_nil(void);
qz_val *qz_bool(int b);
qz_val *qz_int(int32_t v);
qz_val *qz_dbl(double v);
qz_val *qz_string(const char *data, size_t len);
qz_val *qz_bytes(const void *data, size_t len);
qz_val *qz_f64s(const double *data, size_t count);
qz_val *qz_list(qz_val **items, size_t n);       /* takes ownership of the items */
void    qz_free(qz_val *v);

/* ── reading values ── */
int         qz_type(const qz_val *v);
int         qz_to_bool(const qz_val *v);
int32_t     qz_to_int(const qz_val *v);
double      qz_to_dbl(const qz_val *v);           /* ints convert */
const char *qz_to_str(const qz_val *v, size_t *len);  /* QZ_STR / QZ_BYTES; not NUL-terminated */
const double *qz_f64s_data(const qz_val *v, size_t *count);
size_t      qz_len(const qz_val *v);              /* list items, table fields, buffer elements */
qz_val     *qz_at(const qz_val *v, size_t i);     /* list item or table field i (borrowed) */
const char *qz_field_name(const qz_val *v, size_t i);
qz_val     *qz_field(const qz_val *v, const char *name);  /* borrowed; NULL if absent */

#ifdef __cplusplus
}
#endif
#endif
