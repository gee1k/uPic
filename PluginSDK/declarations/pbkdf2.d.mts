/**
 * Derive a password-based key using CommonCrypto PBKDF2-HMAC-SHA256.
 * Declare protocol 2 capability `crypto.pbkdf2.sha256`. Iterations and salt are
 * required and never chosen, lowered or generated implicitly. Follow the target
 * protocol's exact password normalization, salt, iteration and key-length rules.
 * Low iteration counts/empty inputs exist for interoperability, not as safe defaults
 * for a new password-storage design. HKDF cannot replace password stretching.
 * @param {import('../types.js').UPicPBKDF2SHA256Options} options Explicit password/salt bytes, iteration count, optional length (32) and outer encoding (hex).
 * @returns {string} Derived key bytes as lowercase hex, padded Base64 or unpadded Base64URL; no persistent key handle.
 * @throws {Error} For unknown/null options, malformed bytes/Unicode, inputs over 32768 decoded bytes each, iterations outside 1..1000000, output length outside 1..64, iterations*ceil(length/32) over 1000000, or native failure. Errors omit password/salt/key values.
 * @example
 * pbkdf2SHA256({ password: { value: password, encoding: 'utf8' },
 *   salt: { value: protocolSalt, encoding: 'base64' }, iterations: protocolIterations,
 *   length: 32, encoding: 'hex' });
 */
export declare function pbkdf2SHA256(options: import('../types.js').UPicPBKDF2SHA256Options): string;
