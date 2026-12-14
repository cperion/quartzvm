CC      = clang
NCHUNK  = 16
STFLAGS = -O3 -fno-pic -mcmodel=small -ffunction-sections -fno-asynchronous-unwind-tables \
          -fno-stack-protector -fcf-protection=none -fno-jump-tables -fomit-frame-pointer \
          -fno-vectorize -fno-slp-vectorize -Ibuild -Isrc
# interpreter / stack VM handlers: compact 16-byte function alignment for dense I-cache packing
ITFLAGS = -O2 -fno-pic -fno-stack-protector -fcf-protection=none -fno-vectorize -fno-slp-vectorize -falign-functions=16 -Ibuild -Isrc
CFLAGS ?= -O2 -g
RTFLAGS = $(CFLAGS) -fno-pic -fno-stack-protector -fcf-protection=none -Ibuild -Isrc -Wall -Wextra -Werror -Wno-unused-function
LDFLAGS = -no-pie -rdynamic -lm -pthread -ldl
# The VM and Quartz front end are generated from vm/*.qz (lib/c.qz + lib/c_arena.qz + vm/kit/c_kit.qz)
# into src/gen/ for cold-start builds; run `make bootstrap` to regenerate src/gen/*.c from vm/.
VM_MODS = gc shape symtab diag obs value grow types control io actor ffi bc_build bc_verify bc_qasm qir micro runtime svm jit
BOOT_MODS = $(VM_MODS) lang qvm_main quartz_main
VM_OBJS = $(patsubst %,build/vm_%.o,$(VM_MODS)) build/sem_gen.o build/int_table.o build/svm_gen.o
CHUNKS  = $(shell seq 0 $$(($(NCHUNK)-1)))
JITO    = $(foreach i,$(CHUNKS),build/st_jit_$(i).o) build/st_vec_jit.o
INTO    = $(foreach i,$(CHUNKS),build/st_int_$(i).o) build/st_vec_int.o

VM_SRCS = \
	vm/rt/gc.qz vm/rt/shape.qz vm/rt/symtab.qz vm/rt/diag.qz vm/rt/obs.qz vm/rt/value.qz vm/rt/grow.qz \
	vm/rt/types.qz vm/rt/control.qz vm/rt/io.qz vm/rt/actor.qz vm/rt/ffi.qz \
	vm/bc/build.qz vm/bc/verify.qz vm/bc/qasm.qz vm/qir/unit.qz vm/bc/micro.qz \
	vm/exec/runtime.qz vm/exec/svm.qz vm/jit/unit.qz \
	vm/lang/unit.qz vm/main/qvm.qz vm/main/quartz.qz

all: quartzvm qvm quartz build/c_actor_plugin.so

build/c_actor_plugin.so: tests/c_actor_plugin.c src/tilevm_actor.h
	@mkdir -p build
	$(CC) -O2 -shared -fPIC -Isrc tests/c_actor_plugin.c -o $@ -pthread

# The generator: the last ./quartz that linked (build/quartz.gen). Generation (headers, stencils, tables,
# src/gen/) runs it, never a compiler that must first build from the sources being regenerated; a failed link
# keeps both. Cold start (no generator yet): ./quartz is built from src/gen/ + src/gen/seed/.
QZGEN = $(firstword $(wildcard build/quartz.gen) $(wildcard ./quartz))

# Headers, stencils, and semantic tables: generated from vm/spec/ + vm/gen/semantics.qz,
# or copied from src/gen/seed/ when there is no generator yet (cold-start bootstrap).
build/.gen: vm/spec/gen_headers.qz vm/spec/abi.qz vm/gen/semantics.qz vm/spec/bc_spec.qz vm/spec/prim_spec.qz vm/spec/qir_spec.qz lib/c.qz
	@mkdir -p build
	@if [ -n "$(QZGEN)" ]; then \
		$(QZGEN) vm/spec/gen_headers.qz build && \
		$(QZGEN) vm/gen/semantics.qz gen build $(NCHUNK); \
	else \
		cp src/gen/seed/objs.h src/gen/seed/vm.h src/gen/seed/sem_gen.c src/gen/seed/sem_gen.h src/gen/seed/int_table.c src/gen/seed/svm_gen.c src/gen/seed/st_jit_*.c src/gen/seed/st_int_*.c src/gen/seed/st_vec_*.c build/; \
	fi
	@touch $@
build/objs.h build/vm.h build/sem_gen.h build/sem_gen.c build/int_table.c build/svm_gen.c $(JITO:.o=.c) $(INTO:.o=.c): build/.gen ; @:

define compile_threaded
	$(CC) $(1) -S $< -o $@.s && sed -i 's/^\([[:space:]]*\)jmp[[:space:]]\+vm_dispatch\([[:space:]]*#.*\)\?$$/\1jmpq\t*(%r13)/' $@.s && $(CC) -c $@.s -o $@ && rm -f $@.s
endef

build/st_jit_%.o: build/st_jit_%.c build/objs.h
	$(CC) $(STFLAGS) -c $< -o $@
build/st_int_%.o: build/st_int_%.c build/objs.h
	$(call compile_threaded,$(ITFLAGS))
build/st_vec_jit.o: build/st_vec_jit.c build/objs.h
	$(CC) $(STFLAGS) -mavx2 -mfma -c $< -o $@
build/st_vec_int.o: build/st_vec_int.c build/objs.h
	$(call compile_threaded,$(ITFLAGS) -mavx2 -mfma)

build/stencils_gen.h: $(JITO) vm/gen/semantics.qz lib/c.qz
	@if [ -n "$(QZGEN)" ]; then \
		$(QZGEN) vm/gen/semantics.qz extract build/stencils_gen.h build/stencils.bin $(JITO); \
	else \
		cp src/gen/seed/stencils_gen.h src/gen/seed/stencils.bin build/; \
	fi

# The runtime prelude (vm/prelude/prelude.qz): emitted to qasm and embedded as a C string the first
# `asm_begin` assembles; copied from src/gen/seed/ when there is no generator yet (cold-start bootstrap).
build/prelude_gen.h: vm/prelude/prelude.qz vm/spec/core_spec.qz
	@mkdir -p build
	@if [ -n "$(QZGEN)" ]; then \
		QUARTZ_NO_PRELUDE=1 $(QZGEN) emit vm/prelude/prelude.qz > build/prelude.qasm && \
		{ echo '/* generated from vm/prelude/prelude.qz by `quartz emit`: do not edit */'; \
		  echo 'static const char qz_prelude_qasm[] ='; \
		  sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/^/  "/' -e 's/$$/\\n"/' build/prelude.qasm; \
		  echo '  ;'; } > $@.tmp && mv $@.tmp $@; \
	else \
		cp src/gen/seed/prelude_gen.h build/; \
	fi

build/prelude.qbin: build/prelude_gen.h build/stencils_gen.h
	@mkdir -p build
	@if [ -n "$(QZGEN)" ]; then \
		QUARTZ_NO_PRELUDE=1 $(QZGEN) aot-prelude -o $@; \
	elif [ -f src/gen/seed/prelude.qbin ]; then \
		cp src/gen/seed/prelude.qbin $@; \
	else \
		: > $@; \
	fi

build/vm_%.o: src/gen/%.c build/objs.h build/vm.h build/stencils_gen.h build/sem_gen.h build/prelude_gen.h build/prelude.qbin src/tilevm_actor.h
	$(CC) $(RTFLAGS) -c $< -o $@
build/sem_gen.o: build/sem_gen.c build/objs.h build/vm.h build/sem_gen.h
	$(CC) $(RTFLAGS) -c $< -o $@
build/int_table.o: build/int_table.c build/objs.h build/sem_gen.h
	$(CC) $(RTFLAGS) -c $< -o $@
build/svm_gen.o: build/svm_gen.c build/objs.h build/vm.h build/sem_gen.h
	$(call compile_threaded,$(ITFLAGS))
build/lang.o: src/gen/lang.c build/objs.h build/vm.h build/sem_gen.h
	$(CC) $(RTFLAGS) -c $< -o $@
build/qvm_main.o: src/gen/qvm_main.c build/objs.h build/vm.h
	$(CC) $(RTFLAGS) -c $< -o $@
build/quartz_main.o: src/gen/quartz_main.c build/objs.h build/vm.h
	$(CC) $(RTFLAGS) -c $< -o $@

# Standalone QuartzVM (`quartzvm` + `qvm` shorthand): executes wordcode (.qasm), no frontend linked
quartzvm: build/qvm_main.o $(VM_OBJS) $(INTO)
	$(CC) $(RTFLAGS) build/qvm_main.o $(VM_OBJS) $(INTO) -o $@ $(LDFLAGS)

qvm: quartzvm
	ln -sf quartzvm $@

# Quartz language CLI (`quartz`): frontend + embedded QuartzVM (for Transition-1 comptime & execution)
quartz: build/quartz_main.o build/lang.o $(VM_OBJS) $(INTO)
	$(CC) $(RTFLAGS) build/quartz_main.o build/lang.o $(VM_OBJS) $(INTO) -o $@.tmp $(LDFLAGS)
	@mv $@.tmp $@
	@mkdir -p build/gencheck; if timeout 30 ./$@ vm/rt/shape.qz build/gencheck >/dev/null 2>&1; then cp $@ build/quartz.gen; \
	else echo "  WARNING: the new ./quartz cannot generate C (vm/rt/shape.qz): build/quartz.gen kept"; fi

# Embedding (src/quartz.h): the VM as static libraries for C hosts. libquartz also compiles .qz source;
# libqvm runs .qasm from `quartz emit`. Link a host with: build/libquartz.a $(LDFLAGS)
build/libqvm.a: $(VM_OBJS) $(INTO)
	@rm -f $@; ar rcs $@ $^

build/libquartz.a: build/lang.o $(VM_OBJS) $(INTO)
	@rm -f $@; ar rcs $@ $^

build/c_embed_host: tests/embed/c_embed_host.c src/quartz.h build/libquartz.a
	$(CC) $(RTFLAGS) tests/embed/c_embed_host.c build/libquartz.a -o $@ $(LDFLAGS)

embed: build/libqvm.a build/libquartz.a

test-embed: build/c_embed_host
	./build/c_embed_host tests/embed/c_embed_lib.qz

build/qir_concrete.c: vm/qir/concrete_unit.qz vm/spec/qir_spec.qz vm/spec/prim_spec.qz vm/spec/op_spec.qz vm/spec/abi.qz vm/spec/bc_spec.qz quartz
	./quartz vm/qir/concrete_unit.qz build

build/qir_concrete.o: build/qir_concrete.c build/objs.h build/vm.h
	$(CC) $(RTFLAGS) -c $< -o $@

build/sem_handler_demo.h: vm/gen/semantics.qz vm/spec/bc_spec.qz vm/spec/prim_spec.qz quartz
	./quartz vm/gen/semantics.qz emit-handler-demo $@

build/test_qir_oracle: tests/qir_oracle_test.c build/sem_handler_demo.h build/qir_concrete.o build/libquartz.a
	$(CC) $(RTFLAGS) tests/qir_oracle_test.c build/qir_concrete.o build/libquartz.a -o $@ $(LDFLAGS)

test-qir-oracle: build/test_qir_oracle
	./build/test_qir_oracle

# Regenerate src/gen/ from vm/ with the generator (it need not build from the current src/gen/); then `make`
bootstrap:
	@[ -n "$(QZGEN)" ] || $(MAKE) quartz
	@G=build/quartz.gen; [ -x $$G ] || G=./quartz; \
	printf '%s\n' $(VM_SRCS) | xargs -P $(NCHUNK) -I{} sh -c 'echo "  GEN   $$2 -> src/gen/"; "$$1" "$$2" src/gen' _ $$G {}

bootstrap-vm: bootstrap

# Refresh the cold-start seeds (src/gen/seed/) from the headers, stencils, and tables in build/:
seed: build/objs.h build/vm.h build/stencils_gen.h build/sem_gen.c build/prelude_gen.h quartz
	QUARTZ_NO_PRELUDE=1 ./quartz aot-prelude -o build/prelude.qbin
	cp build/objs.h build/vm.h build/sem_gen.c build/sem_gen.h build/int_table.c build/svm_gen.c \
	   build/st_jit_*.c build/st_int_*.c build/st_vec_*.c build/stencils_gen.h build/stencils.bin \
	   build/prelude_gen.h build/prelude.qbin src/gen/seed/

verify-fixpoint: quartz build/.gen build/stencils_gen.h
	@rm -rf build/fixpoint && mkdir -p build/fixpoint
	@./quartz vm/spec/gen_headers.qz build/fixpoint
	@./quartz vm/gen/semantics.qz gen build/fixpoint $(NCHUNK)
	@printf '%s\n' $(VM_SRCS) | xargs -P $(NCHUNK) -I{} ./quartz {} build/fixpoint
	@./quartz vm/gen/semantics.qz extract build/fixpoint/stencils_gen.h build/fixpoint/stencils.bin $(JITO)
	@fail=0; \
	for m in $(BOOT_MODS); do \
		cmp -s "src/gen/$$m.c" "build/fixpoint/$$m.c" || { echo "FIXPOINT DIFF: src/gen/$$m.c"; fail=1; }; \
	done; \
	for f in build/fixpoint/*.h build/fixpoint/*.bin build/fixpoint/sem_gen.c build/fixpoint/int_table.c build/fixpoint/svm_gen.c build/fixpoint/st_jit_*.c build/fixpoint/st_int_*.c build/fixpoint/st_vec_*.c; do \
		b=$$(basename "$$f"); \
		cmp -s "build/$$b" "$$f" || { echo "FIXPOINT DIFF: build/$$b"; fail=1; }; \
	done; \
	rm -rf build/fixpoint; \
	[ $$fail -eq 0 ] && echo "verify-fixpoint OK"

test: quartzvm qvm quartz build/c_actor_plugin.so
	./tests/run.sh

test-gc: quartzvm qvm quartz build/c_actor_plugin.so
	GC_STRESS=1 ./tests/run.sh

clean:
	rm -rf build quartzvm qvm quartz tilevm
.PHONY: all bootstrap bootstrap-vm seed verify-fixpoint test test-gc clean embed test-embed test-qir-oracle
