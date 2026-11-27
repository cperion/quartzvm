/* c_actor_plugin.c — external C shared library testing VM->C and C->VM actors. */
#include "tilevm_actor.h"
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>

/* 1. VM -> C: direct zero-copy grow(f64) buffer reduction (sig "g->d") */
double sum_f64_c(const double* data, uint32_t len) {
    double s = 0.0;
    for (uint32_t i = 0; i < len; i++) s += data[i];
    return s;
}

/* 2. VM -> C: direct int32 function (sig "ii->i") */
int32_t mul_add_i32(int32_t a, int32_t b) { return a * 10 + b; }

/* 3. VM -> C: shaped C struct actor (in: "x:d,y:d,vx:d,vy:d,dt:d", out: "x:d,y:d,vx:d,vy:d") */
typedef struct { double x, y, vx, vy, dt; } BodyIn;
typedef struct { double x, y, vx, vy; } BodyOut;

void step_body(const BodyIn* in, BodyOut* out) {
    out->vx = in->vx;
    out->vy = in->vy - 9.8 * in->dt;
    out->x  = in->x + in->vx * in->dt;
    out->y  = in->y + in->vy * in->dt;
}

/* 4. C -> VM: external C pthread pushing native C structs & raw buffers into a tilevm actor! */
typedef struct { void* vm_actor; int count; } ProdArg;
typedef struct { int32_t id; double x; double y; } SensorEv;

static void* c_producer_thread(void* p) {
    ProdArg* a = (ProdArg*)p;
    void* dst = a->vm_actor;
    int count = a->count;
    free(a);
    for (int i = 0; i < count; i++) {
        SensorEv ev = { i + 1, (double)i * 2.5, (double)(i * i) };
        tilevm_send_cstruct(dst, "id:i,x:d,y:d", &ev);
    }
    double wave[4] = { 1.0, 2.0, 4.0, 8.0 };
    tilevm_send_f64_buf(dst, wave, 4);
    const char* done = "c_done";
    tilevm_send_bytes(dst, done, (uint32_t)strlen(done));
    return NULL;
}

int32_t start_c_producer(void* vm_actor, int32_t count) {
    ProdArg* a = malloc(sizeof(ProdArg));
    a->vm_actor = vm_actor;
    a->count = count;
    pthread_t thr;
    if (pthread_create(&thr, NULL, c_producer_thread, a) != 0) { free(a); return -1; }
    pthread_detach(thr);
    return count;
}

/* 5. Multi-register mixed SysV ABI + zero-copy in-place C struct helpers for `lib/ffi.qz` */
int8_t   ffi_neg_i8(uint8_t x) { return (int8_t)x; }
uint16_t ffi_u16_add(uint16_t a, uint16_t b) { return (uint16_t)(a + b); }
float    ffi_fma_f32(float a, float b, float c) { return a * b + c; }

double ffi_mix_abi(int8_t a, uint16_t b, float c, int64_t d, double e, const int32_t* p) {
    int32_t pv = p ? (p[0] + p[1]) : -100;
    return (double)a + (double)b + (double)c + (double)d + e + (double)pv;
}

void step_body_inplace(BodyOut* b, double dt, int32_t steps) {
    for (int32_t i = 0; i < steps; i++) {
        b->vy -= 9.8 * dt;
        b->x  += b->vx * dt;
        b->y  += b->vy * dt;
    }
}
