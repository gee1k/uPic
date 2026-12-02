/**
 * Obtain cryptographically secure bytes from the operating system. No fallback PRNG is used.
 * Declare protocol 2 capability `crypto.randombytes` in the plugin manifest.
 * @param {import('../types.js').UPicRandomBytesOptions} [options={}] Length defaults to 16 bytes; output defaults to lowercase hex.
 * @returns {string} Random bytes as lowercase hex, padded Base64 or unpadded Base64URL.
 * @throws {Error} For invalid options, length outside 1..1024, unavailable capability or entropy-source failure.
 */
export declare function randomBytes(options?: import('../types.js').UPicRandomBytesOptions): string;
/**
 * Derive key material using RFC 5869 HKDF-SHA256 extract-and-expand.
 * This does not strengthen passwords or create entropy. Choose context-specific `info`
 * and follow the receiving protocol's salt/key requirements. Declare `crypto.hkdf.sha256`.
 * @param {import('../types.js').UPicHKDFSHA256Options} options Explicitly encoded input key material; salt and info default to empty bytes, length to 32, output to hex.
 * @returns {string} Derived bytes, with the same output encoding rules as randomBytes.
 * @throws {Error} For malformed encodings/options, inputs over 32768 decoded bytes each, length outside 1..8160, or unavailable host crypto.
 */
export declare function hkdfSHA256(options: import('../types.js').UPicHKDFSHA256Options): string;
/**
 * Sign UTF-8 metadata with RSASSA-PKCS1-v1_5 and SHA-256 using Apple Security.
 * Declare protocol 2 capability `crypto.rsa.pkcs1v15.sha256`. This does not build
 * a JWT, choose claims or canonicalize an HTTP request; those belong to the plugin.
 * @param {import('../types.js').UPicRSASignOptions} options Single unencrypted PKCS#1/PKCS#8 PEM private key and UTF-8 message; output defaults to padded Base64.
 * @returns {string} RSA signature as padded Base64, unpadded Base64URL or lowercase hex.
 * @throws {Error} For malformed/unsupported PEM or DER, non-RSA or non-2048..4096-bit keys, keys over 16384 ASCII bytes, messages over 32768 UTF-8 bytes, or unavailable host signing.
 */
export declare function rsaSign(options: import('../types.js').UPicRSASignOptions): string;
/**
 * Normalize explicit metadata bytes to canonical Base64 before the native boundary.
 * Both the SDK and native implementation enforce limits independently.
 * @param {import('../types.js').UPicCryptoInput} input Text or encoded bytes with an explicit encoding.
 * @returns {{value: string, encoding: 'base64'}} Canonical padded Base64.
 * @throws {Error} For missing encodings, malformed bytes/Unicode or oversized input.
 */
export declare function boundedInput(input: import('../types.js').UPicCryptoInput): {
    value: string;
    encoding: 'base64';
};
/**
 * Validate the finite option vocabulary without silently accepting misspellings.
 * @param {unknown} options Candidate plain data object.
 * @param {readonly string[]} allowed Permitted property names.
 * @returns {void}
 * @throws {Error} For null/array/non-object input or unknown property names.
 */
export declare function validateOptions(options: unknown, allowed: readonly string[]): void;
/**
 * Resolve an output encoding, never inferring an input encoding.
 * @param {import('../types.js').UPicByteEncoding | undefined} value Requested encoding.
 * @returns {import('../types.js').UPicByteEncoding} Hex by default.
 * @throws {Error} For unsupported encodings.
 */
export declare function outputEncoding(value: import('../types.js').UPicByteEncoding | undefined): import('../types.js').UPicByteEncoding;
