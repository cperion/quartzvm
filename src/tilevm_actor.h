/* tilevm_actor.h — public C API for external C actors & FFI plugins talking to tilevm actors. */
#ifndef TILEVM_ACTOR_H
#define TILEVM_ACTOR_H
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Send messages from any external C thread/callback into a tilevm VM actor's mailbox. */
void tilevm_send_int(void* actor_box, int32_t v);
void tilevm_send_dbl(void* actor_box, double v);
void tilevm_send_bytes(void* actor_box, const void* data, uint32_t len);
void tilevm_send_f64_buf(void* actor_box, const double* data, uint32_t count);

/* Send a native C struct into a tilevm actor's mailbox as a shaped table.
 * spec format: "field1:i,field2:d,..." ('i' = int32_t, 'd' = double, natural C alignment). */
void tilevm_send_cstruct(void* actor_box, const char* spec, const void* c_struct_ptr);

#ifdef __cplusplus
}
#endif
#endif
