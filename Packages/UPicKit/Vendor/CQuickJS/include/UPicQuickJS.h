#ifndef UPIC_QUICKJS_H
#define UPIC_QUICKJS_H
#include <stddef.h>
#include <stdint.h>

/* Callback output is allocated with malloc/strdup and freed by the adapter. */
typedef char *(*UPicCryptoCallback)(const char *request_json);
typedef int (*UPicCancellationCallback)(void *opaque);
/* 0 success, 1 script/contract error, 2 interruption, 3 resource/size error. */
int upic_js_run(const char *source, size_t source_length,
                const char *hook, const char *input, size_t input_length,
                size_t memory_limit, size_t stack_limit, uint32_t timeout_ms,
                size_t output_limit, UPicCryptoCallback crypto,
                UPicCancellationCallback cancelled, void *opaque,
                char **output);
void upic_free(void *pointer);
int upic_inflate_raw(const uint8_t *input, size_t input_length,
                     uint8_t *output, size_t output_length);
uint32_t upic_crc32(const uint8_t *input, size_t input_length);
#endif
