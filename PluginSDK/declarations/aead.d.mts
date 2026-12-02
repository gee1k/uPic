/**
 * Encrypt/authenticate metadata with AES-GCM. Declare protocol 2 `crypto.aes.gcm`.
 * AES keys must contain exactly 16, 24 or 32 bytes. An omitted nonce is generated
 * securely by the host; an explicit nonce must never repeat under the same key.
 * @param {import('../types.js').UPicAEADSealOptions} options Explicit bytes; nonce defaults to 12 secure random bytes, AAD to empty, output to Base64.
 * @returns {import('../types.js').UPicAEADBox} Separate nonce, ciphertext and 16-byte tag with a common explicit encoding.
 * @throws {Error} For malformed bytes/options, invalid key/nonce sizes, metadata over 32768 bytes, unavailable capability or entropy failure.
 */
export declare function aesGCMSeal(options: import('../types.js').UPicAEADSealOptions): import('../types.js').UPicAEADBox;
/**
 * Authenticate and decrypt an AES-GCM metadata box. No partial plaintext is returned.
 * Declare protocol 2 `crypto.aes.gcm`; the key and AAD must match those used to seal.
 * @param {import('../types.js').UPicAEADOpenOptions} options Explicit key, encoded box, optional AAD and plaintext output encoding (default Base64).
 * @returns {string} Authenticated plaintext bytes in the chosen encoding, never a lossy UTF-8 conversion.
 * @throws {Error} For invalid input/bounds, or any authentication failure involving key, nonce, AAD, ciphertext or tag.
 */
export declare function aesGCMOpen(options: import('../types.js').UPicAEADOpenOptions): string;
/**
 * Encrypt/authenticate metadata with IETF ChaCha20-Poly1305, not XChaCha20.
 * Declare protocol 2 `crypto.chacha20poly1305`. Keys contain exactly 32 bytes.
 * Never repeat an explicitly supplied nonce under the same key.
 * @param {import('../types.js').UPicAEADSealOptions} options Explicit bytes; nonce defaults to 12 secure random bytes, AAD to empty, output to Base64.
 * @returns {import('../types.js').UPicAEADBox} Separate nonce, ciphertext and 16-byte tag with a common explicit encoding.
 * @throws {Error} For malformed bytes/options, invalid key/nonce sizes, metadata over 32768 bytes, unavailable capability or entropy failure.
 */
export declare function chachaPolySeal(options: import('../types.js').UPicAEADSealOptions): import('../types.js').UPicAEADBox;
/**
 * Authenticate and decrypt IETF ChaCha20-Poly1305 metadata without partial results.
 * Declare protocol 2 `crypto.chacha20poly1305`; this does not decrypt upload files.
 * @param {import('../types.js').UPicAEADOpenOptions} options Explicit key, encoded box, optional AAD and plaintext output encoding (default Base64).
 * @returns {string} Authenticated plaintext bytes in the chosen encoding.
 * @throws {Error} For invalid input/bounds, or any authentication failure involving key, nonce, AAD, ciphertext or tag.
 */
export declare function chachaPolyOpen(options: import('../types.js').UPicAEADOpenOptions): string;
