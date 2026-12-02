/**
 * Hash exact metadata bytes without interpreting a Base64/hex representation as text.
 * Declare protocol 2 capability `crypto.bytes`; it includes all five supported algorithms.
 * SHA-1 and MD5 are provided for protocol compatibility, not new security designs.
 * Use ctx.file.sha256/md5 for upload-file bytes; this function cannot read files.
 * @param {import('../types.js').UPicDigestBytesOptions} options Explicit algorithm, encoded metadata and optional output encoding.
 * @returns {string} Digest as lowercase hex (default), padded Base64 or unpadded Base64URL.
 * @throws {Error} For unknown/null options, unsupported algorithms/encodings, malformed Unicode/encoded bytes, input over 32768 decoded bytes, or unavailable host crypto. Errors never include input data.
 * @example
 * digestBytes({ algorithm: 'sha256', data: { value: 'AP+A3Q==', encoding: 'base64' } });
 */
export declare function digestBytes(options: import('../types.js').UPicDigestBytesOptions): string;
/**
 * Authenticate exact metadata bytes with an explicitly encoded key.
 * Declare protocol 2 capability `crypto.bytes`. Input encodings are never inferred;
 * an encoded string is decoded before authentication, not signed as UTF-8 text.
 * Empty keys/messages are mathematically supported; selecting a strong key is the
 * plugin author's responsibility. This is not password stretching or signature verification.
 * @param {import('../types.js').UPicHMACBytesOptions} options Explicit algorithm, key/message bytes and optional output encoding; each input is independently limited to 32768 decoded bytes.
 * @returns {string} HMAC as lowercase hex (default), padded Base64 or unpadded Base64URL.
 * @throws {Error} For unknown/null options, unsupported algorithms/encodings, malformed Unicode/encoded bytes, oversized key/message, or unavailable host crypto. Errors never include keys or messages.
 * @example
 * hmacBytes({ algorithm: 'sha256', key: { value: 'aabb', encoding: 'hex' }, message: { value: 'AP+A3Q==', encoding: 'base64' } });
 */
export declare function hmacBytes(options: import('../types.js').UPicHMACBytesOptions): string;
