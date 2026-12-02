/** @module bytes Strict RFC 4648 conversions for encoded bytes, not file or text I/O. */
/**
 * Convert hexadecimal, Base64 or Base64URL text while preserving the represented bytes.
 * This never interprets bytes as UTF-8, reads files, or computes a signature.
 * Standard Base64 input must be padded; Base64URL input may omit padding.
 * Empty values are valid. Whitespace, mixed alphabets and nonzero unused bits are rejected.
 * @param {string} value Encoded input bytes, never raw Unicode text.
 * @param {{from: import('../types.js').UPicByteEncoding, to: import('../types.js').UPicByteEncoding, padding?: boolean}} options Input/output encodings. Output defaults to padded Base64 and unpadded Base64URL; padding is not applicable to hexadecimal.
 * @returns {string} Canonical lowercase hexadecimal or Base64 in the selected alphabet.
 * @throws {Error} For unsupported encodings, malformed input or padding requested for hexadecimal.
 * @example
 * convertBytes(digest('sha256', message), { from: 'hex', to: 'base64url' });
 */
export declare function convertBytes(value: string, { from, to, padding }: {
    from: import('../types.js').UPicByteEncoding;
    to: import('../types.js').UPicByteEncoding;
    padding?: boolean;
}): string;
/**
 * Decode explicitly encoded bytes as strict UTF-8 text, including authenticated metadata.
 * At most 32768 decoded bytes are accepted; encoded input is bounded before allocation.
 * Invalid, truncated, overlong or surrogate UTF-8 sequences throw instead of inserting U+FFFD.
 * A leading BOM is preserved as U+FEFF; no trimming, normalization or JSON parsing occurs.
 * This pure SDK helper does not require a new host capability or read file contents.
 * @param {string} value Hexadecimal, padded Base64 or padded/unpadded Base64URL bytes.
 * @param {import('../types.js').UPicDecodeUTF8Options} options Explicit input encoding; no encoding inference.
 * @returns {string} Exact Unicode text, including NUL, whitespace and a leading BOM.
 * @throws {Error} For invalid options/encoding, malformed bytes/UTF-8 or input over 32768 bytes. Errors never contain input data.
 * @example
 * JSON.parse(decodeUTF8(aesGCMOpen({ key, box }), { encoding: 'base64' }));
 */
export declare function decodeUTF8(value: string, options: import('../types.js').UPicDecodeUTF8Options): string;
/**
 * Encode hexadecimal bytes as standard padded Base64 without a UTF-8 conversion.
 * @param {string} hex Even-length hexadecimal string; empty input is allowed.
 * @returns {string} Standard padded Base64.
 * @throws {Error} For malformed hexadecimal input.
 */
export declare function hexBase64(hex: string): string;
/**
 * Convert canonical standard Base64 to the URL-safe alphabet, retaining padding.
 * This preserves the original helper's valid-input result, including Qiniu's '=' suffix.
 * @param {string} value Standard padded Base64 text; empty input is allowed.
 * @returns {string} URL-safe Base64 with unchanged padding.
 * @throws {Error} For malformed Base64 alphabet, padding or nonzero unused bits.
 */
export declare function urlBase64(value: string): string;
