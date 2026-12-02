/** @module crypto Typed access to host crypto primitives; signing protocols belong to plugins. */
/**
 * Digest UTF-8 text using the host implementation. Use ctx.file digests for file bytes.
 * @param {import('../types.js').UPicDigestAlgorithm} algorithm Digest algorithm.
 * @param {string} value UTF-8 input text.
 * @param {import('../types.js').UPicDigestEncoding} [encoding='hex'] Result encoding.
 * @returns {string} Encoded digest.
 * @throws {Error} If the host rejects an algorithm or encoding.
 */
export declare function digest(algorithm: import('../types.js').UPicDigestAlgorithm, value: string, encoding?: import('../types.js').UPicDigestEncoding): string;
/**
 * Authenticate UTF-8 message text with explicit key/result encodings.
 * Named options distinguish decoded bytes from a hexadecimal-text key.
 * The native uPic.crypto.hmac positional ABI remains unchanged.
 * @param {{algorithm: import('../types.js').UPicDigestAlgorithm, key: string, message: string, encoding?: import('../types.js').UPicDigestEncoding, keyEncoding?: import('../types.js').UPicKeyEncoding}} options Algorithm, key, UTF-8 message; defaults to hex output and utf8 key decoding.
 * @returns {string} HMAC encoded as lowercase hexadecimal or padded Base64.
 * @throws {Error} If the host rejects algorithms, encodings or malformed key bytes.
 */
export declare function hmac({ algorithm, key, message, encoding, keyEncoding }: {
    algorithm: import('../types.js').UPicDigestAlgorithm;
    key: string;
    message: string;
    encoding?: import('../types.js').UPicDigestEncoding;
    keyEncoding?: import('../types.js').UPicKeyEncoding;
}): string;
/**
 * Encode UTF-8 text using the host's standard padded Base64 encoder.
 * @param {string} value UTF-8 text, not arbitrary file bytes.
 * @returns {string} Padded Base64.
 * @throws {Error} If the host rejects or cannot encode the input.
 */
export declare function base64(value: string): string;
