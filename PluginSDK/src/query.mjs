/** @module query Ordered RFC 3986 query encoding; no URL mutation or provider canonicalization. */
import { encode } from './encoding.mjs';

/**
 * Encode decoded query name/value pairs, retaining caller order and repeated names.
 * Each pair emits name=value, including empty names or values. No leading '?' is emitted.
 * Spaces use %20, not '+'. Values must be strings; null, undefined and numeric coercion are rejected.
 * The plugin owns sorting, omitted parameters and signature rules. This is not form-body support.
 * Do not apply this to already encoded or signed query text; doing so double-encodes percent signs.
 * @param {ReadonlyArray<readonly [string, string]>} entries Decoded query pairs in desired wire order.
 * @returns {string} RFC 3986 UTF-8 query text, or an empty string for no entries.
 * @throws {Error} For malformed pairs, non-string/control-containing data or invalid Unicode.
 * @example
 * queryString([['tag', 'one'], ['tag', 'two'], ['name', '照片 +%.png']]);
 */
export function queryString(entries) {
  if (!Array.isArray(entries)) throw new Error('Query parameters must be name/value pairs');
  const encoded = [];
  for (const entry of entries) {
    if (!Array.isArray(entry) || entry.length !== 2 || typeof entry[0] !== 'string' || typeof entry[1] !== 'string'
        || /[\u0000-\u001f\u007f]/.test(entry[0]) || /[\u0000-\u001f\u007f]/.test(entry[1])) {
      throw new Error('Invalid query parameter');
    }
    encoded.push(`${encode(entry[0])}=${encode(entry[1])}`);
  }
  return encoded.join('&');
}
