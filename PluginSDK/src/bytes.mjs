/** @module bytes Strict RFC 4648 conversions for encoded bytes, not file or text I/O. */

const base64Alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

/**
 * Decode whole hexadecimal octets without interpreting them as UTF-8.
 * @param {string} value Even-length hexadecimal text, with either letter case.
 * @returns {Uint8Array} Decoded bytes; an empty string produces an empty array.
 * @throws {Error} For incomplete octets, whitespace or non-hexadecimal characters.
 */
function decodeHex(value) {
  if (!/^(?:[a-fA-F0-9]{2})*$/.test(value)) throw new Error('Invalid hexadecimal bytes');
  const bytes = new Uint8Array(value.length / 2);
  for (let index = 0; index < bytes.length; index++) bytes[index] = parseInt(value.slice(index * 2, index * 2 + 2), 16);
  return bytes;
}

/**
 * Decode a canonical Base64 representation, including zero unused bits.
 * Standard Base64 requires padding; Base64URL accepts padded or unpadded input.
 * Neither form accepts whitespace, mixed alphabets or ignored characters.
 * @param {string} value Encoded bytes.
 * @param {boolean} urlSafe Whether to accept the URL-safe alphabet.
 * @returns {Uint8Array} Exact decoded bytes.
 * @throws {Error} For malformed alphabet, length, padding or nonzero unused bits.
 */
function decodeBase64(value, urlSafe) {
  const alphabet = urlSafe ? /^[A-Za-z0-9_-]*={0,2}$/ : /^[A-Za-z0-9+/]*={0,2}$/;
  if (!alphabet.test(value)) throw new Error('Invalid Base64 bytes');
  const raw = value.replace(/=+$/, '');
  const remainder = raw.length % 4;
  const padding = value.length - raw.length;
  if (remainder === 1 || (padding && (value.length % 4 !== 0 || padding !== 4 - remainder))
      || (!urlSafe && value.length % 4 !== 0)) throw new Error('Invalid Base64 padding');
  const normalized = raw.replace(/-/g, '+').replace(/_/g, '/');
  const tail = normalized.length ? base64Alphabet.indexOf(normalized[normalized.length - 1]) : 0;
  if ((remainder === 2 && (tail & 15) !== 0) || (remainder === 3 && (tail & 3) !== 0)) {
    throw new Error('Noncanonical Base64 padding bits');
  }
  const bytes = new Uint8Array(Math.floor(raw.length * 6 / 8));
  let buffer = 0, bits = 0, output = 0;
  for (const character of normalized) {
    buffer = (buffer << 6) | base64Alphabet.indexOf(character);
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      bytes[output++] = (buffer >>> bits) & 255;
      buffer &= (1 << bits) - 1;
    }
  }
  return bytes;
}

/**
 * Encode bytes without line wrapping or text conversion.
 * @param {Uint8Array} bytes Exact bytes to encode.
 * @param {boolean} urlSafe Whether to use '-' and '_' instead of '+' and '/'.
 * @param {boolean} padding Whether to retain RFC 4648 '=' padding.
 * @returns {string} Canonical Base64 text.
 */
function encodeBase64(bytes, urlSafe, padding) {
  const alphabet = urlSafe ? base64Alphabet.slice(0, 62) + '-_' : base64Alphabet;
  let output = '';
  for (let index = 0; index < bytes.length; index += 3) {
    const a = bytes[index], b = bytes[index + 1], c = bytes[index + 2];
    output += alphabet[a >> 2] + alphabet[((a & 3) << 4) | ((b || 0) >> 4)];
    output += b === undefined ? (padding ? '=' : '') : alphabet[((b & 15) << 2) | ((c || 0) >> 6)];
    output += c === undefined ? (padding ? '=' : '') : alphabet[c & 63];
  }
  return output;
}

/**
 * Convert hexadecimal, Base64 or Base64URL text while preserving the represented bytes.
 * This never interprets bytes as UTF-8, reads files, or computes a signature.
 * Standard Base64 input must be padded; Base64URL input may omit padding.
 * Empty values are valid. Whitespace, mixed alphabets and nonzero unused bits are rejected.
 * @param {string} value Encoded input bytes, never raw Unicode text.
 * @param {{from: import('../types.js').UPicByteEncoding, to: import('../types.js').UPicByteEncoding, padding?: boolean}} options Input/output encodings. Output defaults to padded Base64 and unpadded Base64URL; padding is not applicable to hexadecimal.
 * @returns {string} Canonical lowercase hexadecimal or Base64 in the selected alphabet.
 * @throws {Error} For unsupported encodings, malformed input or padding requested for hexadecimal.
 * @example
 * convertBytes(digest('sha256', message), { from: 'hex', to: 'base64url' });
 */
export function convertBytes(value, { from, to, padding }) {
  if (typeof value !== 'string') throw new Error('Encoded bytes must be a string');
  if (!['hex', 'base64', 'base64url'].includes(from) || !['hex', 'base64', 'base64url'].includes(to)) {
    throw new Error('Unsupported byte encoding');
  }
  if (padding !== undefined && (typeof padding !== 'boolean' || to === 'hex')) throw new Error('Invalid output padding option');
  const bytes = from === 'hex' ? decodeHex(value) : decodeBase64(value, from === 'base64url');
  if (to === 'hex') {
    let output = '';
    for (const byte of bytes) output += byte.toString(16).padStart(2, '0');
    return output;
  }
  return encodeBase64(bytes, to === 'base64url', padding ?? to === 'base64');
}

/**
 * Decode explicitly encoded bytes as strict UTF-8 text, including authenticated metadata.
 * At most 32768 decoded bytes are accepted; encoded input is bounded before allocation.
 * Invalid, truncated, overlong or surrogate UTF-8 sequences throw instead of inserting U+FFFD.
 * A leading BOM is preserved as U+FEFF; no trimming, normalization or JSON parsing occurs.
 * This pure SDK helper does not require a new host capability or read file contents.
 * @param {string} value Hexadecimal, padded Base64 or padded/unpadded Base64URL bytes.
 * @param {import('../types.js').UPicDecodeUTF8Options} options Explicit input encoding; no encoding inference.
 * @returns {string} Exact Unicode text, including NUL, whitespace and a leading BOM.
 * @throws {Error} For invalid options/encoding, malformed bytes/UTF-8 or input over 32768 bytes. Errors never contain input data.
 * @example
 * JSON.parse(decodeUTF8(aesGCMOpen({ key, box }), { encoding: 'base64' }));
 */
export function decodeUTF8(value, options) {
  if (!options || typeof options !== 'object' || Array.isArray(options)
    || Object.keys(options).some(key => key !== 'encoding')
    || !['hex', 'base64', 'base64url'].includes(options.encoding)) throw new Error('Invalid UTF-8 input encoding');
  const maximumEncodedLength = options.encoding === 'hex' ? 65536 : 43692;
  if (typeof value !== 'string' || value.length > maximumEncodedLength) throw new Error('UTF-8 input exceeds 32768 bytes or is not encoded text');
  const bytes = options.encoding === 'hex' ? decodeHex(value) : decodeBase64(value, options.encoding === 'base64url');
  if (bytes.length > 32768) throw new Error('UTF-8 input exceeds 32768 bytes');
  // ECMAScript's URI decoder supplies strict UTF-8 decoding in both QuickJS and
  // author-time engines. Percent-encode every octet so literal '%' remains data.
  let encoded = '';
  for (const byte of bytes) encoded += '%' + byte.toString(16).padStart(2, '0');
  try { return decodeURIComponent(encoded); }
  catch { throw new Error('Invalid UTF-8 bytes'); }
}

/**
 * Encode hexadecimal bytes as standard padded Base64 without a UTF-8 conversion.
 * @param {string} hex Even-length hexadecimal string; empty input is allowed.
 * @returns {string} Standard padded Base64.
 * @throws {Error} For malformed hexadecimal input.
 */
export function hexBase64(hex) {
  if (typeof hex !== 'string') throw new Error('Invalid hexadecimal bytes');
  return encodeBase64(decodeHex(hex), false, true);
}

/**
 * Convert canonical standard Base64 to the URL-safe alphabet, retaining padding.
 * This preserves the original helper's valid-input result, including Qiniu's '=' suffix.
 * @param {string} value Standard padded Base64 text; empty input is allowed.
 * @returns {string} URL-safe Base64 with unchanged padding.
 * @throws {Error} For malformed Base64 alphabet, padding or nonzero unused bits.
 */
export function urlBase64(value) {
  if (typeof value !== 'string') throw new Error('Invalid Base64 bytes');
  decodeBase64(value, false);
  return value.replace(/\+/g, '-').replace(/\//g, '_');
}
