/** @module encoding Portable text/URL/byte encoding; no browser URL or file APIs. */
import { safePath, text } from './validation.mjs';

/**
 * Percent-encode one URI component using RFC 3986 unreserved characters.
 * @param {string} value Decoded Unicode text.
 * @returns {string} UTF-8 percent encoding with uppercase hexadecimal escapes.
 * @throws {URIError} If the input contains an unpaired UTF-16 surrogate.
 */
export function encode(value) {
  return encodeURIComponent(value).replace(/[!'()*]/g, char => `%${char.charCodeAt(0).toString(16).toUpperCase()}`);
}

/**
 * Encode path segments while preserving slashes and repeated separators.
 * @param {string} value Decoded Unicode path; literal percent signs are encoded once.
 * @returns {string} Encoded path without normalization.
 * @throws {URIError} If a segment contains an unpaired UTF-16 surrogate.
 */
export function encodePath(value) { return value.split('/').map(encode).join('/'); }

/**
 * Parse a restricted HTTPS (or optional HTTP) base URL without browser globals.
 * No credentials, query, fragment, IPv6 literals, dot segments or encoded path separators are accepted.
 * Use literal / separators; encoded spaces, Unicode and literal percent bytes remain supported.
 * @param {string} value Absolute base URL; an encoded path is allowed.
 * @param {{allowHTTP?: boolean}} [options] Set `allowHTTP: true` for public access/CDN URLs; keep false for credentialed upload endpoints.
 * @returns {{host: string, path: string, origin: string}} Lowercase authority, decoded path without trailing slash, and normalized origin.
 * @throws {Error} For unsupported syntax, invalid ports, dot paths, encoded slashes or backslashes.
 */
export function endpoint(value, options = {}) {
  const allowHTTP = options?.allowHTTP === true;
  text(value, allowHTTP ? 'HTTP(S) URL' : 'HTTPS URL');
  const match = /^(https?):\/\/([a-zA-Z0-9.-]+)(?::([0-9]+))?(\/[^?#]*)?$/i.exec(value);
  const scheme = match?.[1]?.toLowerCase();
  if (!match || !match[2] || match[2].includes('..') || (scheme !== 'https' && !(allowHTTP && scheme === 'http'))) {
    throw new Error(allowHTTP
      ? 'Expected an HTTP or HTTPS base URL without credentials, query or fragment'
      : 'Expected an HTTPS base URL without credentials, query or fragment');
  }
  const defaultPort = scheme === 'https' ? 443 : 80;
  const port = match[3] ? Number(match[3]) : defaultPort;
  if (port < 1 || port > 65535) throw new Error(allowHTTP ? 'Invalid HTTP(S) port' : 'Invalid HTTPS port');
  const host = match[2].toLowerCase() + (port === defaultPort ? '' : `:${port}`);
  const rawPath = match[4] || '';
  if (/%(?:2f|5c)/i.test(rawPath) || rawPath.includes('\\')) {
    throw new Error('Base URL path cannot contain encoded slashes or backslashes; use literal / separators');
  }
  let path;
  try { path = decodeURIComponent(rawPath); } catch { throw new Error('Invalid URL path encoding'); }
  if (path) safePath(path);
  return { host, path: path.replace(/\/+$/, ''), origin: `${scheme}://${host}` };
}

/**
 * Append an object key to a base URL, preserving exact decoded/encoded path forms.
 * @param {string} base Restricted HTTPS (or optional HTTP) base URL.
 * @param {string} key Decoded object key; slashes retain hierarchy.
 * @param {{allowHTTP?: boolean}} [options] Set `allowHTTP: true` for public access/CDN URLs; keep false for credentialed upload endpoints.
 * @returns {{host: string, rawPath: string, path: string, url: string}} Authority and exact request path/URL representations.
 * @throws {Error} For unsafe base URLs or keys.
 */
export function target(base, key, options = {}) {
  const parsed = endpoint(base, options);
  const rawPath = `${parsed.path}/${safePath(key)}`;
  const path = encodePath(rawPath);
  return { host: parsed.host, rawPath, path, url: parsed.origin + path };
}

/**
 * Format the supplied task clock as UTC basic ISO 8601; never consult wall-clock time.
 * @param {number} seconds Unix epoch seconds supplied by the host.
 * @returns {string} Timestamp such as 20200913T122740Z.
 * @throws {RangeError} If the clock is outside JavaScript's Date range.
 */
export function utcTimestamp(seconds) {
  return new Date(seconds * 1000).toISOString().replace(/[-:]/g, '').replace(/\.\d{3}Z$/, 'Z');
}

// Preserve the existing named exports while sharing one byte-codec implementation.
export { hexBase64, urlBase64 } from './bytes.mjs';
