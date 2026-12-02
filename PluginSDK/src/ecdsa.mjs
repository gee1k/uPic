/** @module ecdsa Bounded P-256/SHA-256 metadata signatures, without provider or token protocols. */
import { boundedInput, outputEncoding, validateOptions } from './key-material.mjs';
import { convertBytes } from './bytes.mjs';

/**
 * Sign UTF-8 metadata using CryptoKit ECDSA on P-256 with SHA-256.
 * Declare protocol 2 capability `crypto.ecdsa.p256.sha256`. A signature is not
 * promised to be deterministic; never use signature equality as verification.
 * @param {import('../types.js').UPicECDSAP256SignOptions} options One unencrypted SEC1/PKCS#8 P-256 private PEM, UTF-8 message, explicit DER/P1363 format and optional outer encoding.
 * @returns {string} Encoded signature bytes; padded Base64 by default, or lowercase hex/unpadded Base64URL.
 * @throws {Error} For invalid options/Unicode, keys over 16384 ASCII bytes, messages over 32768 UTF-8 bytes, malformed PEM/DER, unsupported keys or unavailable signing. Errors omit key material.
 */
export function ecdsaP256Sign(options) {
  validateOptions(options, ['privateKeyPEM', 'message', 'signatureFormat', 'encoding']);
  validatePEM(options.privateKeyPEM);
  validateMessage(options.message);
  validateFormat(options.signatureFormat);
  const encoding = outputEncoding(options.encoding === undefined ? 'base64' : options.encoding);
  return uPic.crypto.ecdsaP256Sign({ ...options, encoding });
}

/**
 * Verify a P-256/SHA-256 signature using one SPKI PEM public key.
 * Signature format and byte encoding are independent and both required.
 * Declare protocol 2 capability `crypto.ecdsa.p256.sha256`.
 * @param {import('../types.js').UPicECDSAP256VerifyOptions} options Public key, original UTF-8 message and explicitly represented signature.
 * @returns {boolean} True only for an authentic signature; false for a well-formed signature with the wrong message/key/signature value.
 * @throws {Error} For invalid options/Unicode/encodings, limits, malformed or non-P256 keys, noncanonical DER, P1363 length other than 64 bytes, or r/s outside 1..n-1. No input fragments are returned in errors.
 */
export function ecdsaP256Verify(options) {
  validateOptions(options, ['publicKeyPEM', 'message', 'signature', 'signatureFormat', 'encoding']);
  validatePEM(options.publicKeyPEM);
  validateMessage(options.message);
  validateFormat(options.signatureFormat);
  if (options.encoding === undefined) throw new Error('ECDSA signature encoding is required');
  const encoding = outputEncoding(options.encoding);
  const maximum = options.signatureFormat === 'der' ? 72 : 64;
  if (typeof options.signature !== 'string' || options.signature.length > maximum * 2) throw new Error('Invalid ECDSA signature input');
  const hex = convertBytes(options.signature, { from: encoding, to: 'hex' });
  const count = hex.length / 2;
  if ((options.signatureFormat === 'p1363' && count !== 64)
    || (options.signatureFormat === 'der' && (count < 8 || count > 72))) throw new Error('Invalid ECDSA signature length');
  return uPic.crypto.ecdsaP256Verify(options);
}

/**
 * Bound the PEM transport before native strict ASN.1 parsing; do not trim secrets.
 * @param {string} value Candidate PEM text, never a filename.
 * @returns {void}
 * @throws {Error} For empty/non-ASCII or oversized input, without echoing it.
 */
function validatePEM(value) {
  if (typeof value !== 'string' || value.length === 0 || value.length > 16384
    || !/^[\x09\x0a\x0d\x20-\x7e]*$/.test(value)) throw new Error('Invalid ECDSA key input');
}

/**
 * Preserve the original message while checking its actual UTF-8 byte length.
 * @param {string} value Original metadata, including any whitespace or NUL.
 * @returns {void}
 * @throws {Error} For malformed Unicode, wrong type or more than 32768 UTF-8 bytes.
 */
function validateMessage(value) {
  if (typeof value !== 'string' || value.length > 32768) throw new Error('Invalid ECDSA message');
  boundedInput({ value, encoding: 'utf8' });
}

/**
 * Require an explicit signature representation instead of inferring it from bytes.
 * @param {import('../types.js').UPicECDSASignatureFormat} value Requested representation.
 * @returns {void}
 * @throws {Error} For a missing/unsupported representation.
 */
function validateFormat(value) {
  if (value !== 'der' && value !== 'p1363') throw new Error('ECDSA signature format must be der or p1363');
}
