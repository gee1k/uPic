/** @module key-material Bounded native primitives for metadata, never file contents or provider protocols. */
import { convertBytes } from './bytes.mjs';

/**
 * Obtain cryptographically secure bytes from the operating system. No fallback PRNG is used.
 * Declare protocol 2 capability `crypto.randombytes` in the plugin manifest.
 * @param {import('../types.js').UPicRandomBytesOptions} [options={}] Length defaults to 16 bytes; output defaults to lowercase hex.
 * @returns {string} Random bytes as lowercase hex, padded Base64 or unpadded Base64URL.
 * @throws {Error} For invalid options, length outside 1..1024, unavailable capability or entropy-source failure.
 */
export function randomBytes(options = {}) {
  validateOptions(options, ['length', 'encoding']);
  const length = boundedLength(options.length, 16, 1024);
  const encoding = outputEncoding(options.encoding);
  return uPic.crypto.randomBytes({ length, encoding });
}

/**
 * Derive key material using RFC 5869 HKDF-SHA256 extract-and-expand.
 * This does not strengthen passwords or create entropy. Choose context-specific `info`
 * and follow the receiving protocol's salt/key requirements. Declare `crypto.hkdf.sha256`.
 * @param {import('../types.js').UPicHKDFSHA256Options} options Explicitly encoded input key material; salt and info default to empty bytes, length to 32, output to hex.
 * @returns {string} Derived bytes, with the same output encoding rules as randomBytes.
 * @throws {Error} For malformed encodings/options, inputs over 32768 decoded bytes each, length outside 1..8160, or unavailable host crypto.
 */
export function hkdfSHA256(options) {
  validateOptions(options, ['inputKeyMaterial', 'salt', 'info', 'length', 'encoding']);
  const length = boundedLength(options.length, 32, 8160);
  const encoding = outputEncoding(options.encoding);
  const inputKeyMaterial = boundedInput(options.inputKeyMaterial);
  const salt = options.salt === undefined ? { value: '', encoding: /** @type {const} */ ('base64') } : boundedInput(options.salt);
  const info = options.info === undefined ? { value: '', encoding: /** @type {const} */ ('base64') } : boundedInput(options.info);
  return uPic.crypto.hkdfSHA256({ inputKeyMaterial, salt, info, length, encoding });
}

/**
 * Sign UTF-8 metadata with RSASSA-PKCS1-v1_5 and SHA-256 using Apple Security.
 * Declare protocol 2 capability `crypto.rsa.pkcs1v15.sha256`. This does not build
 * a JWT, choose claims or canonicalize an HTTP request; those belong to the plugin.
 * @param {import('../types.js').UPicRSASignOptions} options Single unencrypted PKCS#1/PKCS#8 PEM private key and UTF-8 message; output defaults to padded Base64.
 * @returns {string} RSA signature as padded Base64, unpadded Base64URL or lowercase hex.
 * @throws {Error} For malformed/unsupported PEM or DER, non-RSA or non-2048..4096-bit keys, keys over 16384 ASCII bytes, messages over 32768 UTF-8 bytes, or unavailable host signing.
 */
export function rsaSign(options) {
  validateOptions(options, ['privateKeyPEM', 'message', 'encoding']);
  if (typeof options.privateKeyPEM !== 'string' || options.privateKeyPEM.length === 0
    || options.privateKeyPEM.length > 16384 || !/^[\x09\x0a\x0d\x20-\x7e]*$/.test(options.privateKeyPEM)) {
    throw new Error('Invalid RSA private key input');
  }
  if (typeof options.message !== 'string' || options.message.length > 32768) throw new Error('Invalid RSA message');
  // Validation counts actual UTF-8 bytes and rejects isolated surrogates.
  boundedInput({ value: options.message, encoding: 'utf8' });
  const encoding = outputEncoding(options.encoding === undefined ? 'base64' : options.encoding);
  return uPic.crypto.rsaSign({ privateKeyPEM: options.privateKeyPEM, message: options.message, encoding });
}

/**
 * Normalize explicit metadata bytes to canonical Base64 before the native boundary.
 * Both the SDK and native implementation enforce limits independently.
 * @param {import('../types.js').UPicCryptoInput} input Text or encoded bytes with an explicit encoding.
 * @returns {{value: string, encoding: 'base64'}} Canonical padded Base64.
 * @throws {Error} For missing encodings, malformed bytes/Unicode or oversized input.
 */
export function boundedInput(input) {
  validateOptions(input, ['value', 'encoding']);
  if (typeof input.value !== 'string' || input.value.length > 65536) throw new Error('Invalid or oversized crypto input');
  let value;
  if (input.encoding === 'utf8') {
    try { encodeURIComponent(input.value); } catch { throw new Error('Invalid crypto UTF-8 text'); }
    value = uPic.crypto.base64(input.value);
  } else {
    value = convertBytes(input.value, { from: input.encoding, to: 'base64' });
  }
  const count = value.length / 4 * 3 - (value.endsWith('==') ? 2 : value.endsWith('=') ? 1 : 0);
  if (count > 32768) throw new Error('Crypto input exceeds 32768 bytes');
  return { value, encoding: 'base64' };
}

/**
 * Validate the finite option vocabulary without silently accepting misspellings.
 * @param {unknown} options Candidate plain data object.
 * @param {readonly string[]} allowed Permitted property names.
 * @returns {void}
 * @throws {Error} For null/array/non-object input or unknown property names.
 */
export function validateOptions(options, allowed) {
  if (!options || typeof options !== 'object' || Array.isArray(options)
    || Object.keys(options).some(key => !allowed.includes(key))) throw new Error('Invalid crypto options');
}

/**
 * Validate byte counts before calling native code, including NaN/fractional values.
 * @param {number | undefined} value Requested count.
 * @param {number} fallback Default count.
 * @param {number} maximum Inclusive upper bound.
 * @returns {number} Bounded integer byte count.
 * @throws {Error} For any non-integer or out-of-range count.
 */
function boundedLength(value, fallback, maximum) {
  const count = value === undefined ? fallback : value;
  if (!Number.isSafeInteger(count) || count < 1 || count > maximum) throw new Error('Invalid crypto output length');
  return count;
}

/**
 * Resolve an output encoding, never inferring an input encoding.
 * @param {import('../types.js').UPicByteEncoding | undefined} value Requested encoding.
 * @returns {import('../types.js').UPicByteEncoding} Hex by default.
 * @throws {Error} For unsupported encodings.
 */
export function outputEncoding(value) {
  if (value === undefined) return 'hex';
  if (!['hex', 'base64', 'base64url'].includes(value)) throw new Error('Invalid crypto output encoding');
  return value;
}
