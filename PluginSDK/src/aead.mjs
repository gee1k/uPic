/** @module aead Bounded authenticated encryption of metadata, implemented by native CryptoKit. */
import { boundedInput, outputEncoding, validateOptions } from './key-material.mjs';

/**
 * Encrypt/authenticate metadata with AES-GCM. Declare protocol 2 `crypto.aes.gcm`.
 * AES keys must contain exactly 16, 24 or 32 bytes. An omitted nonce is generated
 * securely by the host; an explicit nonce must never repeat under the same key.
 * @param {import('../types.js').UPicAEADSealOptions} options Explicit bytes; nonce defaults to 12 secure random bytes, AAD to empty, output to Base64.
 * @returns {import('../types.js').UPicAEADBox} Separate nonce, ciphertext and 16-byte tag with a common explicit encoding.
 * @throws {Error} For malformed bytes/options, invalid key/nonce sizes, metadata over 32768 bytes, unavailable capability or entropy failure.
 */
export function aesGCMSeal(options) { return uPic.crypto.aesGCMSeal(normalizeSeal(options, [16, 24, 32])); }

/**
 * Authenticate and decrypt an AES-GCM metadata box. No partial plaintext is returned.
 * Declare protocol 2 `crypto.aes.gcm`; the key and AAD must match those used to seal.
 * @param {import('../types.js').UPicAEADOpenOptions} options Explicit key, encoded box, optional AAD and plaintext output encoding (default Base64).
 * @returns {string} Authenticated plaintext bytes in the chosen encoding, never a lossy UTF-8 conversion.
 * @throws {Error} For invalid input/bounds, or any authentication failure involving key, nonce, AAD, ciphertext or tag.
 */
export function aesGCMOpen(options) { return uPic.crypto.aesGCMOpen(normalizeOpen(options, [16, 24, 32])); }

/**
 * Encrypt/authenticate metadata with IETF ChaCha20-Poly1305, not XChaCha20.
 * Declare protocol 2 `crypto.chacha20poly1305`. Keys contain exactly 32 bytes.
 * Never repeat an explicitly supplied nonce under the same key.
 * @param {import('../types.js').UPicAEADSealOptions} options Explicit bytes; nonce defaults to 12 secure random bytes, AAD to empty, output to Base64.
 * @returns {import('../types.js').UPicAEADBox} Separate nonce, ciphertext and 16-byte tag with a common explicit encoding.
 * @throws {Error} For malformed bytes/options, invalid key/nonce sizes, metadata over 32768 bytes, unavailable capability or entropy failure.
 */
export function chachaPolySeal(options) { return uPic.crypto.chachaPolySeal(normalizeSeal(options, [32])); }

/**
 * Authenticate and decrypt IETF ChaCha20-Poly1305 metadata without partial results.
 * Declare protocol 2 `crypto.chacha20poly1305`; this does not decrypt upload files.
 * @param {import('../types.js').UPicAEADOpenOptions} options Explicit key, encoded box, optional AAD and plaintext output encoding (default Base64).
 * @returns {string} Authenticated plaintext bytes in the chosen encoding.
 * @throws {Error} For invalid input/bounds, or any authentication failure involving key, nonce, AAD, ciphertext or tag.
 */
export function chachaPolyOpen(options) { return uPic.crypto.chachaPolyOpen(normalizeOpen(options, [32])); }

/**
 * Normalize a seal request without inventing protocol defaults or a nonce in JS.
 * @param {import('../types.js').UPicAEADSealOptions} options Caller input.
 * @param {readonly number[]} keySizes Allowed decoded key lengths.
 * @returns {import('../types.js').UPicAEADSealOptions} Canonical Base64 inputs and explicit output encoding.
 * @throws {Error} For unsupported fields, malformed bytes or invalid lengths.
 */
function normalizeSeal(options, keySizes) {
  validateOptions(options, ['key', 'plaintext', 'nonce', 'aad', 'encoding']);
  const key = sizedInput(options.key, keySizes);
  const plaintext = boundedInput(options.plaintext);
  const aad = optionalAAD(options.aad);
  const encoding = outputEncoding(options.encoding === undefined ? 'base64' : options.encoding);
  return options.nonce === undefined ? { key, plaintext, aad, encoding }
    : { key, plaintext, aad, encoding, nonce: sizedInput(options.nonce, [12]) };
}

/**
 * Normalize open inputs and require a complete box with a single known encoding.
 * @param {import('../types.js').UPicAEADOpenOptions} options Caller input.
 * @param {readonly number[]} keySizes Allowed decoded key lengths.
 * @returns {import('../types.js').UPicAEADOpenOptions} Canonical Base64 box and explicit output encoding.
 * @throws {Error} For missing box fields, malformed bytes, tag/nonce sizes or oversized metadata.
 */
function normalizeOpen(options, keySizes) {
  validateOptions(options, ['key', 'box', 'aad', 'encoding']);
  const key = sizedInput(options.key, keySizes);
  const aad = optionalAAD(options.aad);
  const encoding = outputEncoding(options.encoding === undefined ? 'base64' : options.encoding);
  validateOptions(options.box, ['nonce', 'ciphertext', 'tag', 'encoding']);
  if (options.box.encoding === undefined) throw new Error('AEAD box encoding is required');
  const inputEncoding = outputEncoding(options.box.encoding);
  const nonce = sizedInput({ value: options.box.nonce, encoding: inputEncoding }, [12]);
  const tag = sizedInput({ value: options.box.tag, encoding: inputEncoding }, [16]);
  const ciphertext = boundedInput({ value: options.box.ciphertext, encoding: inputEncoding });
  return { key, aad, encoding, box: { nonce: nonce.value, ciphertext: ciphertext.value, tag: tag.value, encoding: 'base64' } };
}

/**
 * Require exact decoded key, nonce or tag lengths after strict byte decoding.
 * @param {import('../types.js').UPicCryptoInput} input Explicit text or encoded bytes.
 * @param {readonly number[]} sizes Allowed byte lengths.
 * @returns {{value: string, encoding: 'base64'}} Canonical encoded input.
 * @throws {Error} For malformed input or unexpected length; never includes input values.
 */
function sizedInput(input, sizes) {
  const normalized = boundedInput(input);
  const text = normalized.value;
  const count = text.length / 4 * 3 - (text.endsWith('==') ? 2 : text.endsWith('=') ? 1 : 0);
  if (!sizes.includes(count)) throw new Error('Invalid AEAD key, nonce or tag length');
  return normalized;
}

/**
 * Resolve authenticated additional data without interpreting its protocol structure.
 * @param {import('../types.js').UPicCryptoInput | undefined} input Explicit AAD bytes.
 * @returns {{value: string, encoding: 'base64'}} Empty bytes when omitted, otherwise strict canonical bytes.
 * @throws {Error} For malformed or oversized AAD.
 */
function optionalAAD(input) { return input === undefined ? { value: '', encoding: 'base64' } : boundedInput(input); }
