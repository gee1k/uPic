/**
 * Sign UTF-8 metadata using CryptoKit ECDSA on P-256 with SHA-256.
 * Declare protocol 2 capability `crypto.ecdsa.p256.sha256`. A signature is not
 * promised to be deterministic; never use signature equality as verification.
 * @param {import('../types.js').UPicECDSAP256SignOptions} options One unencrypted SEC1/PKCS#8 P-256 private PEM, UTF-8 message, explicit DER/P1363 format and optional outer encoding.
 * @returns {string} Encoded signature bytes; padded Base64 by default, or lowercase hex/unpadded Base64URL.
 * @throws {Error} For invalid options/Unicode, keys over 16384 ASCII bytes, messages over 32768 UTF-8 bytes, malformed PEM/DER, unsupported keys or unavailable signing. Errors omit key material.
 */
export declare function ecdsaP256Sign(options: import('../types.js').UPicECDSAP256SignOptions): string;
/**
 * Verify a P-256/SHA-256 signature using one SPKI PEM public key.
 * Signature format and byte encoding are independent and both required.
 * Declare protocol 2 capability `crypto.ecdsa.p256.sha256`.
 * @param {import('../types.js').UPicECDSAP256VerifyOptions} options Public key, original UTF-8 message and explicitly represented signature.
 * @returns {boolean} True only for an authentic signature; false for a well-formed signature with the wrong message/key/signature value.
 * @throws {Error} For invalid options/Unicode/encodings, limits, malformed or non-P256 keys, noncanonical DER, P1363 length other than 64 bytes, or r/s outside 1..n-1. No input fragments are returned in errors.
 */
export declare function ecdsaP256Verify(options: import('../types.js').UPicECDSAP256VerifyOptions): boolean;
