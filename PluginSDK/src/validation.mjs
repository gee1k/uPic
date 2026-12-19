/** @module validation General input checks with fixed errors that never echo secret values. */

/**
 * Require nonempty text without ASCII controls; suitable for configuration and header values.
 * @param {unknown} value Candidate value.
 * @param {string} label Public field label used in errors, never the value itself.
 * @returns {string} The unchanged validated text.
 * @throws {Error} When text is missing or contains control characters.
 */
export function text(value, label) {
  if (typeof value !== 'string' || value.length === 0) throw new Error(`${label} is required`);
  if (/[\u0000-\u001f\u007f]/.test(value)) throw new Error(`${label} contains control characters`);
  return value;
}

/**
 * Read a nonempty ordinary configuration field, optionally using a default.
 * @param {Pick<import('../types.js').UPicContext, 'config'>} ctx Current task snapshot.
 * @param {string} name Manifest field ID.
 * @param {string} [fallback] Default when the field is absent or empty.
 * @returns {string} Validated configuration text.
 * @throws {Error} When neither value nor default is valid.
 */
export function field(ctx, name, fallback) {
  const value = ctx.config[name];
  return text(value === undefined || value === '' ? fallback : value, name);
}

/**
 * Read a required credential; errors reveal only the field ID.
 * @param {Pick<import('../types.js').UPicContext, 'secrets'>} ctx Current task snapshot.
 * @param {string} name Secret field ID in the manifest.
 * @returns {string} Unchanged credential text.
 * @throws {Error} When missing or unsafe for a request field.
 */
export function secret(ctx, name) { return text(ctx.secrets[name], name); }

/**
 * Read an optional credential without converting an absent value to the string "undefined".
 * @param {Pick<import('../types.js').UPicContext, 'secrets'>} ctx Current task snapshot.
 * @param {string} name Secret field ID in the manifest.
 * @returns {string} Validated credential or an empty string.
 * @throws {Error} When a supplied credential contains control characters.
 */
export function optionalSecret(ctx, name) {
  const value = ctx.secrets[name];
  return value ? text(value, name) : '';
}

/**
 * Read a single-line API credential, ignoring whitespace around pasted values.
 * @param {Pick<import('../types.js').UPicContext, 'secrets'>} ctx Current task snapshot.
 * @param {string} name Secret field ID.
 * @param {boolean} [optional] Allow absent or blank credentials.
 * @returns {string} Trimmed text without internal control characters.
 */
export function trimmedSecret(ctx, name, optional = false) {
  const value = ctx.secrets[name]?.trim();
  return optional && !value ? '' : text(value, name);
}

/**
 * Validate an ASCII hostname or bracketed IPv6 literal without browser URL APIs.
 * @param {string} host Host without a port.
 * @returns {boolean} Whether the host is supported.
 */
export function validHost(host) {
  if (!host.startsWith('[')) return /^[a-z0-9.-]+$/i.test(host) && !host.includes('..');
  if (!host.endsWith(']')) return false;
  let address = host.slice(1, -1);
  if (address.includes('.')) {
    const tail = address.slice(address.lastIndexOf(':') + 1).split('.');
    if (tail.length !== 4 || tail.some(n => !/^(0|[1-9]\d{0,2})$/.test(n) || Number(n) > 255)) return false;
    address = address.slice(0, address.lastIndexOf(':') + 1) + '0:0';
  }
  const halves = address.split('::');
  if (halves.length > 2) return false;
  const groups = halves.flatMap(half => half ? half.split(':') : []);
  return (halves.length === 2 ? groups.length < 8 : groups.length === 8)
    && groups.every(group => /^[a-f0-9]{1,4}$/i.test(group));
}

/**
 * Preserve an object path exactly while rejecting segments HTTP clients may normalize.
 * @param {string} value Decoded object key or path.
 * @returns {string} Unchanged path, including repeated slashes.
 * @throws {Error} For empty/control-containing paths or standalone dot segments.
 */
export function safePath(value) {
  text(value, 'object key');
  if (value.split('/').some(part => part === '.' || part === '..')) {
    throw new Error('Dot path segments are not supported');
  }
  return value;
}

/**
 * Validate host-supplied file metadata and task time without accessing file bytes.
 * @param {import('../types.js').UPicContext} ctx Current task snapshot.
 * @returns {void}
 * @throws {Error} For unsafe names, invalid sizes/digests/time, or ambiguous object paths.
 */
export function validateFile(ctx) {
  text(ctx.file.name, 'file name');
  text(ctx.file.mimeType, 'MIME type');
  if (!Number.isSafeInteger(ctx.file.size) || ctx.file.size < 0) throw new Error('Invalid file size');
  if (!/^[a-f0-9]{64}$/.test(ctx.file.sha256)) throw new Error('Host must supply the file SHA-256 in lowercase hex');
  if (!/^[a-f0-9]{32}$/.test(ctx.file.md5)) throw new Error('Host must supply the file MD5 in lowercase hex');
  if (!Number.isSafeInteger(ctx.nowSeconds) || ctx.nowSeconds < 0) throw new Error('Invalid task time');
  safePath(ctx.objectKey);
}

/**
 * Validate a public result URL without rewriting signed query bytes.
 * This check complements, but never replaces, host URL and network permission checks.
 * @param {unknown} value Candidate HTTP or HTTPS URL from the provider.
 * @returns {string} Unchanged URL.
 * @throws {Error} For non-HTTP(S) URLs, credentials, whitespace/backslashes, invalid Unicode,
 * ports outside 1..65535 or more than 8192 UTF-8 bytes. Signed query bytes remain unchanged.
 */
export function resultURL(value) {
  const url = text(value, 'result URL');
  const match = /^(https?):\/\/(\[[^\]]+\]|[a-zA-Z0-9.-]+)(?::([0-9]+))?(?:[/?#]|$)/i.exec(url);
  const scheme = match?.[1]?.toLowerCase();
  const port = match?.[3] === undefined ? (scheme === 'https' ? 443 : 80) : Number(match[3]);
  if (!match || !validHost(match[2]) || /[\s\\]/.test(url) || port < 1 || port > 65535 || url.length > 8192) {
    throw new Error('Provider returned an invalid HTTP(S) URL');
  }
  let encoded;
  try { encoded = encodeURIComponent(url); } catch { throw new Error('Provider returned an invalid HTTP(S) URL'); }
  // Each percent triplet represents one UTF-8 octet. Unescaped ASCII is one byte.
  if (encoded.replace(/%[0-9A-F]{2}/g, 'x').length > 8192) throw new Error('Provider returned an HTTP(S) URL longer than 8192 bytes');
  return url;
}
