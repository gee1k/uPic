/** @module oss Alibaba Cloud OSS V4 PutObject, with host-computed Content-MD5. */
import { endpoint, expectStatus, field, hexBase64, resultURL, safePath, trimmedSecret, target, utcTimestamp, validateFile } from '@upic/plugin-sdk';
import { signRequest } from './signing.mjs';

/**
 * Normalize an Alibaba Cloud OSS V4 signing region (trimmed, lowercase, without accidental `oss-` prefix).
 * @param {string} raw Configured region value (e.g. `cn-hangzhou` or `oss-cn-hangzhou`).
 * @returns {string} Canonical OSS V4 signing region.
 */
function normalizeRegion(raw) {
  const normalized = raw.trim().replace(/^oss-/i, '').toLowerCase();
  if (!normalized || !/^[a-z0-9-]+$/.test(normalized)) throw new Error('Invalid OSS region');
  return normalized;
}

/**
 * Prepare OSS PutObject with bucket-inclusive canonical URI and an optional STS token.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Immutable upload task snapshot.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} Signed file request with a 15-minute start deadline.
 * @throws {Error} For invalid bucket/endpoint, metadata, or missing credentials.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  const base = field(ctx, 'endpoint').trim(), bucket = field(ctx, 'bucket').trim();
  if (endpoint(base).path || !/^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$/.test(bucket)) throw new Error('Use an OSS bucket endpoint and a valid bucket name');
  const region = normalizeRegion(field(ctx, 'region'));
  const destination = target(base, ctx.objectKey);
  /** @type {Record<string, string>} */
  const headers = { 'content-type': ctx.file.mimeType, 'content-md5': hexBase64(ctx.file.md5),
    'x-oss-date': utcTimestamp(ctx.nowSeconds), 'x-oss-content-sha256': 'UNSIGNED-PAYLOAD' };
  const token = trimmedSecret(ctx, 'sessionToken', true);
  if (token) headers['x-oss-security-token'] = token;
  headers.authorization = signRequest({ method: 'PUT', path: `/${bucket}${destination.path}`,
    headers, timestamp: headers['x-oss-date'], region,
    accessKey: trimmedSecret(ctx, 'accessKey'), secretKey: trimmedSecret(ctx, 'secretKey') }).authorization;
  return { url: destination.url, method: 'PUT', headers, body: { kind: 'file' },
    idempotent: true, expiresAt: ctx.nowSeconds + 900, resultURL: target(field(ctx, 'publicBaseURL').trim(), ctx.objectKey).url };
}

/**
 * Validate OSS's HTTP/XML success and retain the object key without storing response credentials.
 * @param {import('@upic/plugin-sdk').UPicFinishContext} ctx Task, prepared request, and response.
 * @returns {import('@upic/plugin-sdk').UPicResult} Configured public URL and object key.
 * @throws {Error} For failed status, embedded XML errors, or invalid public URL.
 */
export function finishUpload(ctx) {
  expectStatus(ctx.response, { label: 'OSS' });
  if (/<(?:[a-zA-Z0-9_]+:)?Error(?:\s|>)/.test(ctx.response.body)) throw new Error('OSS returned an upload error');
  return { url: resultURL(ctx.prepared.resultURL), remoteID: ctx.objectKey };
}

/**
 * Prepare a signed OSS V4 DeleteObject request for a previously uploaded object key.
 * @param {import('@upic/plugin-sdk').UPicDeleteContext} ctx Immutable delete task snapshot.
 * @returns {import('@upic/plugin-sdk').UPicPreparedDelete} Signed DELETE request.
 * @throws {Error} For invalid bucket/endpoint, missing key, or missing credentials.
 */
export function prepareDelete(ctx) {
  const key = safePath(ctx.record?.remoteKey || ctx.record?.remoteID || '');
  const base = field(ctx, 'endpoint').trim(), bucket = field(ctx, 'bucket').trim();
  if (endpoint(base).path || !/^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$/.test(bucket)) throw new Error('Use an OSS bucket endpoint and a valid bucket name');
  const region = normalizeRegion(field(ctx, 'region'));
  const nowSeconds = Number.isSafeInteger(ctx.nowSeconds) && /** @type {number} */ (ctx.nowSeconds) >= 0
    ? /** @type {number} */ (ctx.nowSeconds) : Math.floor(Date.now() / 1000);
  const destination = target(base, key);
  /** @type {Record<string, string>} */
  const headers = { 'x-oss-date': utcTimestamp(nowSeconds), 'x-oss-content-sha256': 'UNSIGNED-PAYLOAD' };
  const token = trimmedSecret(ctx, 'sessionToken', true);
  if (token) headers['x-oss-security-token'] = token;
  headers.authorization = signRequest({ method: 'DELETE', path: `/${bucket}${destination.path}`,
    headers, timestamp: headers['x-oss-date'], region,
    accessKey: trimmedSecret(ctx, 'accessKey'), secretKey: trimmedSecret(ctx, 'secretKey') }).authorization;
  return { method: 'DELETE', url: destination.url, headers };
}

/**
 * Validate OSS DeleteObject HTTP/XML success without echoing server bodies.
 * @param {import('@upic/plugin-sdk').UPicFinishDeleteContext} ctx Delete task and HTTP response.
 * @returns {import('@upic/plugin-sdk').UPicDeleteResult} Confirmed deletion marker.
 * @throws {Error} For failed status or embedded XML errors.
 */
export function finishDelete(ctx) {
  expectStatus(ctx.response, { statuses: [200, 202, 204], label: 'OSS' });
  const body = typeof ctx.response.bodyText === 'string' ? ctx.response.bodyText : (ctx.response.body || '');
  if (/<(?:[a-zA-Z0-9_]+:)?Error(?:\s|>)/.test(body)) throw new Error('OSS returned a delete error');
  return { deleted: true };
}
