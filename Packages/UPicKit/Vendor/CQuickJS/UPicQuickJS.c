#include "include/UPicQuickJS.h"
#include "quickjs.h"
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <zlib.h>

typedef struct {
    uint64_t deadline;
    int interrupted;
    UPicCryptoCallback crypto;
    UPicCancellationCallback cancelled;
    void *opaque;
    size_t output_limit;
} UPicExecution;

static uint64_t monotonic_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

static int interrupt(JSRuntime *runtime, void *opaque) {
    (void)runtime;
    UPicExecution *execution = opaque;
    if (monotonic_ns() >= execution->deadline ||
        (execution->cancelled && execution->cancelled(execution->opaque))) {
        execution->interrupted = 1;
        return 1;
    }
    return 0;
}

static JSValue crypto_call(JSContext *ctx, JSValueConst this_value,
                           int argc, JSValueConst *argv, int magic) {
    (void)this_value;
    UPicExecution *execution = JS_GetContextOpaque(ctx);
    int required = magic == 0 ? 2 : magic == 1 ? 3 : 1;
    int maximum = magic == 0 ? 3 : magic == 1 ? 5 : 1;
    if (argc < required || argc > maximum || !execution->crypto)
        return JS_ThrowTypeError(ctx, "Invalid crypto arguments");
    JSValue arguments = JS_NewArray(ctx);
    JS_SetPropertyUint32(ctx, arguments, 0, JS_NewInt32(ctx, magic));
    for (int i = 0; i < argc; i++) {
        if ((magic < 3 && !JS_IsString(argv[i])) ||
            (magic >= 3 && (!JS_IsObject(argv[i]) || JS_IsFunction(ctx, argv[i])))) {
            JS_FreeValue(ctx, arguments);
            return JS_ThrowTypeError(ctx, "Invalid crypto argument type");
        }
        JS_SetPropertyUint32(ctx, arguments, (uint32_t)i + 1, JS_DupValue(ctx, argv[i]));
    }
    JSValue encoded = JS_JSONStringify(ctx, arguments, JS_UNDEFINED, JS_UNDEFINED);
    JS_FreeValue(ctx, arguments);
    if (JS_IsException(encoded)) return encoded;
    size_t length = 0;
    const char *request = JS_ToCStringLen(ctx, &length, encoded);
    JS_FreeValue(ctx, encoded);
    if (!request) return JS_EXCEPTION;
    if (length > execution->output_limit) {
        JS_FreeCString(ctx, request);
        return JS_ThrowRangeError(ctx, "Crypto input too large");
    }
    if (interrupt(JS_GetRuntime(ctx), execution)) {
        JS_FreeCString(ctx, request);
        return JS_ThrowInternalError(ctx, "Crypto execution interrupted");
    }
    char *response = execution->crypto(request);
    JS_FreeCString(ctx, request);
    if (interrupt(JS_GetRuntime(ctx), execution)) {
        free(response);
        return JS_ThrowInternalError(ctx, "Crypto execution interrupted");
    }
    if (!response) return JS_ThrowTypeError(ctx, "Unsupported crypto arguments");
    /* AEAD seal returns a JSON box; ECDSA verify returns an actual boolean.
       Preserve every previous operation's return type. */
    JSValue result;
    if (magic == 6 || magic == 8) {
        size_t response_length = strlen(response);
        if (response_length > execution->output_limit) {
            free(response);
            return JS_ThrowRangeError(ctx, "Crypto output too large");
        }
        result = JS_ParseJSON(ctx, response, response_length, "crypto-result.json");
    } else if (magic == 13) {
        if (strcmp(response, "true") == 0) result = JS_NewBool(ctx, 1);
        else if (strcmp(response, "false") == 0) result = JS_NewBool(ctx, 0);
        else result = JS_ThrowTypeError(ctx, "Invalid crypto result");
    } else {
        result = JS_NewString(ctx, response);
    }
    free(response);
    return result;
}

int upic_js_run(const char *source, size_t source_length,
                const char *hook, const char *input, size_t input_length,
                size_t memory_limit, size_t stack_limit, uint32_t timeout_ms,
                size_t output_limit, UPicCryptoCallback crypto,
                UPicCancellationCallback cancelled, void *opaque,
                char **output) {
    *output = NULL;
    int status = 1;
    UPicExecution execution = { monotonic_ns() + (uint64_t)timeout_ms * 1000000ULL,
        0, crypto, cancelled, opaque, output_limit };
    JSRuntime *runtime = JS_NewRuntime();
    if (!runtime) return 3;
    JS_SetMemoryLimit(runtime, memory_limit);
    JS_SetMaxStackSize(runtime, stack_limit);
    JS_SetInterruptHandler(runtime, interrupt, &execution);
    JS_SetCanBlock(runtime, 0);
    JSContext *ctx = JS_NewContext(runtime);
    if (!ctx) { JS_FreeRuntime(runtime); return 3; }
    JS_SetContextOpaque(ctx, &execution);
    JSValue global = JS_GetGlobalObject(ctx);
    JSValue api = JS_NewObject(ctx);
    JSValue crypto_object = JS_NewObject(ctx);
    const char *names[] = { "digest", "hmac", "base64", "randomBytes", "hkdfSHA256", "rsaSign",
        "aesGCMSeal", "aesGCMOpen", "chachaPolySeal", "chachaPolyOpen", "digestBytes", "hmacBytes",
        "ecdsaP256Sign", "ecdsaP256Verify", "pbkdf2SHA256" };
    for (int i = 0; i < 15; i++) {
        JS_SetPropertyStr(ctx, crypto_object, names[i],
            JS_NewCFunctionMagic(ctx, crypto_call, names[i], 1, JS_CFUNC_generic_magic, i));
    }
    JS_SetPropertyStr(ctx, api, "crypto", crypto_object);
    JS_SetPropertyStr(ctx, global, "uPic", api);

    /* JSON encoding is performed through the C API, not replaceable globals. */
    JSValue script = JS_Eval(ctx, source, source_length, "plugin.js", JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(script)) { JS_FreeValue(ctx, script); goto done; }
    JS_FreeValue(ctx, script);
    JSValue function = JS_GetPropertyStr(ctx, global, hook);
    if (!JS_IsFunction(ctx, function)) { JS_FreeValue(ctx, function); goto done; }
    JSValue argument = JS_ParseJSON(ctx, input, input_length, "context.json");
    if (JS_IsException(argument)) { JS_FreeValue(ctx, function); goto done; }
    JSValue result = JS_Call(ctx, function, JS_UNDEFINED, 1, &argument);
    JS_FreeValue(ctx, argument);
    JS_FreeValue(ctx, function);
    if (JS_IsException(result)) { JS_FreeValue(ctx, result); goto done; }
    /* This SDK uses synchronous hooks. Never run a hidden pending-job loop. */
    if (!JS_IsObject(result) || (int)JS_PromiseState(ctx, result) >= 0) {
        JS_FreeValue(ctx, result); goto done;
    }
    JSValue encoded = JS_JSONStringify(ctx, result, JS_UNDEFINED, JS_UNDEFINED);
    JS_FreeValue(ctx, result);
    if (JS_IsException(encoded)) { JS_FreeValue(ctx, encoded); goto done; }
    size_t length = 0;
    const char *json = JS_ToCStringLen(ctx, &length, encoded);
    JS_FreeValue(ctx, encoded);
    if (json) {
        if (length <= output_limit) {
            *output = malloc(length + 1);
            if (*output) { memcpy(*output, json, length); (*output)[length] = 0; status = 0; }
            else status = 3;
        } else status = 3;
        JS_FreeCString(ctx, json);
    }
done:
    if (execution.interrupted) status = 2;
    JS_FreeValue(ctx, global);
    JS_FreeContext(ctx);
    JS_FreeRuntime(runtime);
    return status;
}

void upic_free(void *pointer) { free(pointer); }

int upic_inflate_raw(const uint8_t *input, size_t input_length,
                     uint8_t *output, size_t output_length) {
    if (input_length > UINT32_MAX || output_length > UINT32_MAX) return 0;
    z_stream stream = {0};
    stream.next_in = (Bytef *)input;
    stream.avail_in = (uInt)input_length;
    stream.next_out = output;
    stream.avail_out = (uInt)(output_length ? output_length : 1);
    if (inflateInit2(&stream, -MAX_WBITS) != Z_OK) return 0;
    int result = inflate(&stream, Z_FINISH);
    int valid = result == Z_STREAM_END && stream.total_out == output_length &&
                stream.total_in == input_length;
    inflateEnd(&stream);
    return valid;
}
uint32_t upic_crc32(const uint8_t *input, size_t input_length) {
    return (uint32_t)crc32(0, input, (uInt)input_length);
}
