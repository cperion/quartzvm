// vm/sym/test_sym.c — Standalone ASan/UBSan Symbolic PE Test Harness
#include "vm.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char** argv) {
  const char* in_path = NULL;
  const char* out_path = NULL;
  for (int i = 1; i < argc; i++) {
    if (strncmp(argv[i], "--pe-budget=", 12) == 0) {
      sym_pe_budget = atoi(argv[i] + 12);
    } else if (strncmp(argv[i], "--pe-rec=", 9) == 0) {
      sym_pe_rec = atoi(argv[i] + 9);
    } else if (!in_path) {
      in_path = argv[i];
    } else if (!out_path) {
      out_path = argv[i];
    }
  }
  if (!in_path) {
    fprintf(stderr, "usage: test_sym [--pe-budget=N] [--pe-rec=N] <in.qasm> [out.qasm]\n");
    return 2;
  }

  bc_init();
  gc_init();
  jit_init();
  gc_enabled = 0;
  gc_set_loading(1);
  Program* prog = asm_load(in_path);
  gc_set_loading(0);
  gc_enabled = 1;

  sym_run(prog);

  FILE* out = out_path ? fopen(out_path, "w") : stdout;
  if (!out) {
    perror("fopen");
    return 1;
  }
  asm_dump(prog, out);
  if (out_path) fclose(out);
  return 0;
}
