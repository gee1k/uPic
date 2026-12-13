/**
 * Percent-encode one URI component using RFC 3986 unreserved characters.
 * @param {string} value Decoded Unicode text.
 * @returns {string} UTF-8 percent encoding with uppercase hexadecimal escapes.
 * @throws {URIError} If the input contains an unpaired UTF-16 surrogate.
 */
export declare function encode(value: string): string;
/**
 * Encode path segments while preserving slashes and repeated separators.
 * @param {string} value Decoded Unicode path; literal percent signs are encoded once.
 * @returns {string} Encoded path without normalization.
 * @throws {URIError} If a segment contains an unpaired UTF-16 surrogate.
 */
export declare function encodePath(value: string): string;
/**
 * Parse a restricted HTTPS (or optional HTTP) base URL without browser globals.
 * No credentials, query, fragment, IPv6 literals, dot segments or encoded path separators are accepted.
 * Use literal / separators; encoded spaces, Unicode and literal percent bytes remain supported.
 * @param {string} value Absolute base URL; an encoded path is allowed.
 * @param {{allowHTTP?: boolean}} [options] Set `allowHTTP: true` for public access/CDN URLs; keep false for credentialed upload endpoints.
 * @returns {{host: string, path: string, origin: string}} Lowercase authority, decoded path without trailing slash, and normalized origin.
 * @throws {Error} For unsupported syntax, invalid ports, dot paths, encoded slashes or backslashes.
 */
export declare function endpoint(value: string, options?: {
    allowHTTP?: boolean;
}): {
    host: string;
    path: string;
    origin: string;
};
/**
 * Append an object key to a base URL, preserving exact decoded/encoded path forms.
 * @param {string} base Restricted HTTPS (or optional HTTP) base URL.
 * @param {string} key Decoded object key; slashes retain hierarchy.
 * @param {{allowHTTP?: boolean}} [options] Set `allowHTTP: true` for public access/CDN URLs; keep false for credentialed upload endpoints.
 * @returns {{host: string, rawPath: string, path: string, url: string}} Authority and exact request path/URL representations.
 * @throws {Error} For unsafe base URLs or keys.
 */
export declare function target(base: string, key: string, options?: {
    allowHTTP?: boolean;
}): {
    host: string;
    rawPath: string;
    path: string;
    url: string;
};
/**
 * Format the supplied task clock as UTC basic ISO 8601; never consult wall-clock time.
 * @param {number} seconds Unix epoch seconds supplied by the host.
 * @returns {string} Timestamp such as 20200913T122740Z.
 * @throws {RangeError} If the clock is outside JavaScript's Date range.
 */
export declare function utcTimestamp(seconds: number): string;
export { hexBase64, urlBase64 } from './bytes.mjs';
