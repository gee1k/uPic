/** @module pbkdf2 Bounded native PBKDF2-HMAC-SHA256 password derivation, never service authentication. */
import { boundedInput, outputEncoding, validateOptions } from './key-material.mjs';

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
export function pbkdf2SHA256(options) {
  validateOptions(options, ['password', 'salt', 'iterations', 'length', 'encoding']);
  const iterations = options.iterations;
  const length = options.length === undefined ? 32 : options.length;
  if (!Number.isSafeInteger(iterations) || iterations < 1 || iterations > 1000000) throw new Error('PBKDF2 iterations must be an integer from 1 to 1000000');
  if (!Number.isSafeInteger(length) || length < 1 || length > 64) throw new Error('PBKDF2 length must be an integer from 1 to 64 bytes');
  if (iterations * Math.ceil(length / 32) > 1000000) throw new Error('PBKDF2 work limit exceeded; iterations * ceil(length / 32) must not exceed 1000000');
  const encoding = outputEncoding(options.encoding);
  const password = boundedInput(options.password);
  const salt = boundedInput(options.salt);
  return uPic.crypto.pbkdf2SHA256({ password, salt, iterations, length, encoding });
}
