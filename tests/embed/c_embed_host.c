/* tests/embed/c_embed_host.c — a C program hosting Quartz through src/quartz.h (`make test-embed`). */
#include "quartz.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int failures = 0;

#define CHECK(cond, what) do { \
    if (cond) printf("ok   %s\n", what); \
    else { printf("FAIL %s (line %d)\n", what, __LINE__); failures++; } \
  } while (0)

static int name_is(const char *name, const char *want) { return name != NULL && strcmp(name, want) == 0; }

static int str_is(const qz_val *v, const char *want) {
  size_t n = 0;
  const char *s = qz_to_str(v, &n);
  return s != NULL && n == strlen(want) && memcmp(s, want, n) == 0;
}

int main(int argc, char **argv) {
  if (argc < 2) { fprintf(stderr, "usage: %s lib.qz\n", argv[0]); return 2; }
  setvbuf(stdout, NULL, _IOLBF, 0);

  qz_vm *vm = qz_open(0, NULL);
  CHECK(vm != NULL, "qz_open");
  CHECK(qz_open(0, NULL) == NULL, "a second qz_open is refused");
  CHECK(qz_call(vm, "add", NULL, 0, NULL) == QZ_ERR, "qz_call before loading fails");

  CHECK(qz_load_file(vm, "/nonexistent/x.qz") == QZ_ERR && strstr(qz_error(vm), "cannot open"),
        "a missing file is an error, not an exit");
  int st = qz_load_file(vm, argv[1]);
  if (st != QZ_OK) { printf("FAIL load: %s\n", qz_error(vm)); return 1; }
  printf("ok   qz_load_file %s\n", argv[1]);
  CHECK(qz_load_file(vm, argv[1]) == QZ_ERR, "a second program is refused");

  /* scalars */
  qz_val *a[2] = { qz_int(40), qz_int(2) };
  qz_val *out = NULL;
  CHECK(qz_call(vm, "add", a, 2, &out) == QZ_OK && qz_type(out) == QZ_INT && qz_to_int(out) == 42,
        "add(40, 2) == 42");
  qz_free(out); qz_free(a[0]); qz_free(a[1]);

  qz_val *d[2] = { qz_dbl(1.5), qz_int(2) };
  CHECK(qz_call(vm, "add", d, 2, &out) == QZ_OK && qz_type(out) == QZ_DBL && qz_to_dbl(out) == 3.5,
        "add(1.5, 2) == 3.5");
  qz_free(out); qz_free(d[0]); qz_free(d[1]);

  /* strings */
  qz_val *name = qz_string("C", 1);
  CHECK(qz_call(vm, "greet", &name, 1, &out) == QZ_OK && qz_type(out) == QZ_STR && str_is(out, "hello, C"),
        "greet(\"C\") == \"hello, C\"");
  qz_free(out);

  /* a type contract on the Quartz side rejects a wrong argument, and the VM stays usable */
  qz_val *notstr = qz_int(7);
  CHECK(qz_call(vm, "greet", &notstr, 1, &out) == QZ_ERR && out == NULL, "greet(7) fails its `: str` contract");
  printf("     (%s)\n", qz_error(vm));
  qz_free(notstr);
  CHECK(qz_call(vm, "greet", &name, 1, &out) == QZ_OK && str_is(out, "hello, C"), "the VM works after that error");
  qz_free(out); qz_free(name);

  /* errors raised by Quartz */
  qz_val *n3 = qz_int(3);
  CHECK(qz_call(vm, "boom", &n3, 1, &out) == QZ_ERR && strcmp(qz_error(vm), "boom 3") == 0,
        "@error comes back as QZ_ERR with its message");
  qz_free(n3);
  CHECK(qz_call(vm, "missing", NULL, 0, &out) == QZ_ERR && strstr(qz_error(vm), "has no 'missing'"),
        "a name outside the API is an error");
  CHECK(qz_call(vm, "add", NULL, 0, &out) == QZ_ERR && strstr(qz_error(vm), "takes 2"),
        "a wrong argument count is an error");
  CHECK(qz_call(vm, "version", NULL, 0, &out) == QZ_ERR && strstr(qz_error(vm), "not a function"),
        "a non-function API entry is an error");

  /* state persists across calls */
  qz_call(vm, "bump", NULL, 0, &out); qz_free(out);
  CHECK(qz_call(vm, "bump", NULL, 0, &out) == QZ_OK && qz_to_int(out) == 2, "globals keep their state across calls");
  qz_free(out);

  /* buffers, tables, lists */
  double xs[4] = { 1.0, 2.0, 3.0, 6.0 };
  qz_val *buf = qz_f64s(xs, 4);
  CHECK(qz_call(vm, "summary", &buf, 1, &out) == QZ_OK && qz_type(out) == QZ_TABLE && qz_len(out) == 3,
        "summary(xs) returns a 3-field table");
  CHECK(qz_to_int(qz_field(out, "n")) == 4 && qz_to_dbl(qz_field(out, "sum")) == 12.0 &&
        qz_to_dbl(qz_field(out, "mean")) == 3.0, "table fields by name");
  CHECK(name_is(qz_field_name(out, 0), "n") && name_is(qz_field_name(out, 2), "mean"),
        "table field names in order");
  qz_free(out);
  qz_val *sa[2] = { buf, qz_dbl(0.5) };
  size_t cnt = 0;
  CHECK(qz_call(vm, "scaled", sa, 2, &out) == QZ_OK && qz_type(out) == QZ_F64S &&
        qz_f64s_data(out, &cnt)[3] == 3.0 && cnt == 4, "scaled(xs, 0.5) returns a grow(f64)");
  qz_free(out); qz_free(sa[1]); qz_free(buf);

  qz_val *items[2] = { qz_string("x", 1), qz_int(9) };
  qz_val *lst = qz_list(items, 2);
  qz_val *pa[2] = { lst, qz_bool(1) };
  CHECK(qz_call(vm, "pair", pa, 2, &out) == QZ_OK && qz_type(out) == QZ_LIST && qz_len(out) == 2 &&
        qz_type(qz_at(out, 0)) == QZ_LIST && str_is(qz_at(qz_at(out, 0), 0), "x") &&
        qz_to_int(qz_at(qz_at(out, 0), 1)) == 9 && qz_to_bool(qz_at(out, 1)) == 1,
        "nested lists go in and come back");
  qz_free(out); qz_free(pa[0]); qz_free(pa[1]);

  /* the real thing: examples/json2csv.qz, called from C */
  const char *json = "[{\"id\": 1, \"name\": \"a, b\", \"ok\": true, \"note\": null},\n"
                     " {\"id\": 2, \"name\": \"say \\\"hi\\\"\", \"ok\": false, \"note\": \"caf\\u00e9\"}]";
  const char *want = "id,name,ok,note\n1,\"a, b\",true,\n2,\"say \"\"hi\"\"\",false,caf\xc3\xa9\n";
  qz_val *in = qz_string(json, strlen(json));
  CHECK(qz_call(vm, "json_to_csv", &in, 1, &out) == QZ_OK && str_is(out, want), "json_to_csv from C");
  qz_free(out); qz_free(in);
  qz_val *bad = qz_string("[{\"id\": 1}, {\"nope\": 2}]", 24);
  CHECK(qz_call(vm, "json_to_csv", &bad, 1, &out) == QZ_ERR && strstr(qz_error(vm), "expected key"),
        "json_to_csv rejects mismatched keys");
  printf("     (%s)\n", qz_error(vm));
  qz_free(bad);

  qz_close(vm);
  CHECK(qz_call(vm, "add", NULL, 0, &out) == QZ_ERR, "no call after qz_close");

  if (failures) { printf("%d check(s) failed\n", failures); return 1; }
  printf("all checks passed\n");
  return 0;
}
