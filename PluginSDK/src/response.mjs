/** @module response Generic HTTP/JSON checks; provider success rules remain in each plugin. */
import { text } from './validation.mjs';

/** @param {unknown} value Candidate status. @returns {boolean} Whether it is an integer HTTP status code. */
function validStatus(value) { return typeof value === 'number' && Number.isInteger(value) && value >= 100 && value <= 599; }

/**
 * Require a permitted HTTP status without exposing response bodies or headers.
 * The default 2xx range only confirms HTTP success, not a provider's upload result.
 * @param {import('../types.js').UPicResponse} response Host-delivered HTTP response.
 * @param {{statuses?: readonly number[], label?: string}} [options] Exact allowed statuses, or all 2xx when omitted. label is a static public service name, never server data or a credential.
 * @returns {void}
 * @throws {Error} For invalid status configuration or an unexpected HTTP status. Only a numeric status and the supplied public label appear in the error.
 */
export function expectStatus(response, { statuses, label = 'Upload service' } = {}) {
  text(label, 'response label');
  if (!validStatus(response.status)) throw new Error(`${label} returned an invalid HTTP status`);
  if (statuses !== undefined && (!Array.isArray(statuses) || !statuses.length || !Array.from(statuses).every(validStatus))) {
    throw new Error('Expected HTTP statuses must be a nonempty list of status codes');
  }
  if (statuses ? !statuses.includes(response.status) : response.status < 200 || response.status >= 300) {
    throw new Error(`${label} upload failed (HTTP ${response.status})`);
  }
}

/**
 * Narrow an untrusted JSON value to an object with unknown fields.
 * This validates only object shape; each plugin must check its own fields and success marker.
 * @param {unknown} value Parsed JSON value, including a nested property.
 * @param {string} [label='Upload service'] Static public label used in errors, never a server-supplied value.
 * @returns {Record<string, unknown>} The original object without cloning, merging or invoking values.
 * @throws {Error} For null, arrays or other non-object values; the rejected value is never reflected.
 */
export function jsonObject(value, label = 'Upload service') {
  text(label, 'response label');
  if (value === null || typeof value !== 'object' || Array.isArray(value)) throw new Error(`${label} returned an invalid response`);
  return /** @type {Record<string, unknown>} */ (value);
}

/**
 * Check HTTP status and parse an object response without leaking JSON parser excerpts.
 * No content-type assumption or provider success-field interpretation is made.
 * Arrays, primitives, empty responses and malformed JSON are rejected.
 * @param {import('../types.js').UPicResponse} response Bounded text response from the native host.
 * @param {{statuses?: readonly number[], label?: string}} [options] Same status/public-label contract as expectStatus.
 * @returns {Record<string, unknown>} Parsed object whose fields still require protocol validation.
 * @throws {Error} For HTTP failure, malformed JSON or a non-object response, without including the body.
 */
export function jsonResponse(response, options = {}) {
  expectStatus(response, options);
  const label = options.label ?? 'Upload service';
  let value;
  try { value = JSON.parse(response.body); } catch { throw new Error(`${label} returned invalid JSON`); }
  return jsonObject(value, label);
}

/**
 * Read one header case-insensitively without splitting, trimming or reinterpreting it.
 * A missing header returns undefined; an explicitly empty header remains an empty string.
 * Ambiguous case-variant duplicates are rejected even when their values agree.
 * HTTP libraries may already combine repeated fields: this helper does not undo that combination,
 * parse Set-Cookie, resolve Location URLs, or change network permissions.
 * @param {import('../types.js').UPicResponse} response Host response and its string header dictionary.
 * @param {string} name ASCII HTTP field name.
 * @returns {string | undefined} Unchanged field value, or undefined if absent.
 * @throws {Error} For an invalid name, duplicate matching names or control characters in the selected value. Header values are never reflected in errors.
 */
export function responseHeader(response, name) {
  if (typeof name !== 'string' || !/^[!#$%&'*+.^_`|~0-9A-Za-z-]+$/.test(name)) throw new Error('Invalid response header name');
  const names = Object.keys(response.headers).filter(key => key.toLowerCase() === name.toLowerCase());
  if (names.length > 1) throw new Error('Ambiguous response header');
  if (!names.length) return undefined;
  const value = response.headers[names[0]];
  if (typeof value !== 'string' || /[\u0000-\u0008\u000a-\u001f\u007f]/.test(value)) throw new Error('Invalid response header value');
  return value;
}
