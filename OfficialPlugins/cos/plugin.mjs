/** @module cos Tencent Cloud COS XML API PutObject with temporary-token support. */
import { endpoint, expectStatus, field, hexBase64, resultURL, safePath, trimmedSecret, target, validateFile } from '@upic/plugin-sdk';
import { signRequest } from './signing.mjs';

/**
 * Prepare a COS file request; the signing path remains decoded while the wire URL is encoded.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Immutable upload task snapshot.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} PUT request valid for 15 minutes, with 60 seconds of clock skew allowance.
 * @throws {Error} For invalid endpoint, file metadata or missing credentials.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  const base = field(ctx, 'endpoint').trim();
  if (endpoint(base).path) throw new Error('Use a COS bucket endpoint without a path');
  const destination = target(base, ctx.objectKey);
  /** @type {Record<string, string>} */
  const headers = { host: destination.host, 'content-type': ctx.file.mimeType, 'content-md5': hexBase64(ctx.file.md5) };
  const token = trimmedSecret(ctx, 'sessionToken', true);
  if (token) headers['x-cos-security-token'] = token;
  const expiry = ctx.nowSeconds + 900;
  headers.authorization = signRequest({ method: 'PUT', rawPath: destination.rawPath, headers,
    keyTime: `${ctx.nowSeconds - 60};${expiry}`, accessKey: trimmedSecret(ctx, 'accessKey'), secretKey: trimmedSecret(ctx, 'secretKey') }).authorization;
  // Sign the bracketed IPv6 authority, then let URLSession emit Host from the URL.
  if (destination.host.startsWith('[')) delete headers.host;
  return { url: destination.url, method: 'PUT', headers, body: { kind: 'file' },
    idempotent: true, expiresAt: expiry, resultURL: target(field(ctx, 'publicBaseURL').trim(), ctx.objectKey).url };
}

/**
 * Accept COS HTTP/XML success and expose only the public URL plus object key.
 * @param {import('@upic/plugin-sdk').UPicFinishContext} ctx Task, prepared request, and response.
 * @returns {import('@upic/plugin-sdk').UPicResult} Public upload result.
 * @throws {Error} For failed status, embedded XML errors, or an unsafe URL.
 */
export function finishUpload(ctx) {
  expectStatus(ctx.response, { label: 'COS' });
  if (/<(?:[a-zA-Z0-9_]+:)?Error(?:\s|>)/.test(ctx.response.body)) throw new Error('COS returned an upload error');
  return { url: resultURL(ctx.prepared.resultURL), remoteID: ctx.objectKey };
}

/**
 * Prepare a signed COS XML API DeleteObject request for a previously uploaded object key.
 * @param {import('@upic/plugin-sdk').UPicDeleteContext} ctx Immutable delete task snapshot.
 * @returns {import('@upic/plugin-sdk').UPicPreparedDelete} Signed DELETE request.
 * @throws {Error} For invalid endpoint, missing key, or missing credentials.
 */
export function prepareDelete(ctx) {
  const key = safePath(ctx.record?.remoteKey || ctx.record?.remoteID || '');
  const base = field(ctx, 'endpoint').trim();
  if (endpoint(base).path) throw new Error('Use a COS bucket endpoint without a path');
  const nowSeconds = Number.isSafeInteger(ctx.nowSeconds) && /** @type {number} */ (ctx.nowSeconds) >= 0
    ? /** @type {number} */ (ctx.nowSeconds) : Math.floor(Date.now() / 1000);
  const destination = target(base, key);
  /** @type {Record<string, string>} */
  const headers = { host: destination.host };
  const token = trimmedSecret(ctx, 'sessionToken', true);
  if (token) headers['x-cos-security-token'] = token;
  const expiry = nowSeconds + 900;
  headers.authorization = signRequest({ method: 'DELETE', rawPath: destination.rawPath, headers,
    keyTime: `${nowSeconds - 60};${expiry}`, accessKey: trimmedSecret(ctx, 'accessKey'), secretKey: trimmedSecret(ctx, 'secretKey') }).authorization;
  if (destination.host.startsWith('[')) delete headers.host;
  return { method: 'DELETE', url: destination.url, headers };
}

/**
 * Validate COS DeleteObject HTTP/XML success without echoing response bodies.
 * @param {import('@upic/plugin-sdk').UPicFinishDeleteContext} ctx Delete task and HTTP response.
 * @returns {import('@upic/plugin-sdk').UPicDeleteResult} Confirmed deletion marker.
 * @throws {Error} For failed status or embedded XML errors.
 */
export function finishDelete(ctx) {
  expectStatus(ctx.response, { statuses: [200, 202, 204], label: 'COS' });
  const body = typeof ctx.response.bodyText === 'string' ? ctx.response.bodyText : (ctx.response.body || '');
  if (/<(?:[a-zA-Z0-9_]+:)?Error(?:\s|>)/.test(body)) throw new Error('COS returned a delete error');
  return { deleted: true };
}
