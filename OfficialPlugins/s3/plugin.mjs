/** @module s3 Amazon S3 / compatible single-request PutObject implementation. */
import { expectStatus, field, hexBase64, optionalSecret, resultURL, safePath, secret, target, utcTimestamp, validateFile } from '@upic/plugin-sdk';
import { signRequest } from './signing.mjs';

/**
 * Prepare a signed file PUT with Content-MD5 integrity validation, including
 * Object Lock retention uploads; no bucket ACL or retention policy is changed.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Immutable upload task snapshot.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} Request valid for 15 minutes; endpoint already includes the bucket.
 * @throws {Error} For missing credentials, unsafe URLs/keys, or invalid file metadata.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  const destination = target(field(ctx, 'endpoint').trim(), ctx.objectKey);
  const region = field(ctx, 'region', 'us-east-1').trim().toLowerCase();
  /** @type {Record<string, string>} */
  const headers = { host: destination.host, 'content-type': ctx.file.mimeType, 'content-md5': hexBase64(ctx.file.md5),
    'x-amz-date': utcTimestamp(ctx.nowSeconds), 'x-amz-content-sha256': ctx.file.sha256 };
  const token = optionalSecret(ctx, 'sessionToken');
  if (token) headers['x-amz-security-token'] = token;
  headers.authorization = signRequest({ method: 'PUT', path: destination.path, headers,
    payloadHash: ctx.file.sha256, timestamp: headers['x-amz-date'],
    region, accessKey: secret(ctx, 'accessKey'),
    secretKey: secret(ctx, 'secretKey') }).authorization;
  return { url: destination.url, method: 'PUT', headers, body: { kind: 'file' },
    idempotent: true, expiresAt: ctx.nowSeconds + 900, resultURL: target(field(ctx, 'publicBaseURL').trim(), ctx.objectKey).url };
}

/**
 * Accept an S3 success response and return the configured public URL, never a private API URL.
 * XML error documents are rejected even when a compatible endpoint returns HTTP 200.
 * @param {import('@upic/plugin-sdk').UPicFinishContext} ctx Original task plus persisted request and response.
 * @returns {import('@upic/plugin-sdk').UPicResult} Public URL and exact object key.
 * @throws {Error} For HTTP/XML errors or an invalid result URL; response bodies are not echoed.
 */
export function finishUpload(ctx) {
  expectStatus(ctx.response, { label: 'S3' });
  if (/<(?:[a-zA-Z0-9_]+:)?Error(?:\s|>)/.test(ctx.response.body)) throw new Error('S3 returned an upload error');
  return { url: resultURL(ctx.prepared.resultURL), remoteID: ctx.objectKey };
}

const EMPTY_SHA256 = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';

/**
 * Prepare a signed S3 DeleteObject request for a previously uploaded object key.
 * @param {import('@upic/plugin-sdk').UPicDeleteContext} ctx Immutable delete task snapshot.
 * @returns {import('@upic/plugin-sdk').UPicPreparedDelete} Signed DELETE request.
 * @throws {Error} For missing credentials, unsafe endpoint/key, or missing record key.
 */
export function prepareDelete(ctx) {
  const key = safePath(ctx.record?.remoteKey || ctx.record?.remoteID || '');
  const nowSeconds = Number.isSafeInteger(ctx.nowSeconds) && /** @type {number} */ (ctx.nowSeconds) >= 0
    ? /** @type {number} */ (ctx.nowSeconds) : Math.floor(Date.now() / 1000);
  const destination = target(field(ctx, 'endpoint').trim(), key);
  const region = field(ctx, 'region', 'us-east-1').trim().toLowerCase();
  /** @type {Record<string, string>} */
  const headers = { host: destination.host, 'x-amz-date': utcTimestamp(nowSeconds), 'x-amz-content-sha256': EMPTY_SHA256 };
  const token = optionalSecret(ctx, 'sessionToken');
  if (token) headers['x-amz-security-token'] = token;
  headers.authorization = signRequest({ method: 'DELETE', path: destination.path, headers,
    payloadHash: EMPTY_SHA256, timestamp: headers['x-amz-date'],
    region, accessKey: secret(ctx, 'accessKey'),
    secretKey: secret(ctx, 'secretKey') }).authorization;
  return { method: 'DELETE', url: destination.url, headers };
}

/**
 * Validate S3 DeleteObject response status and reject embedded XML errors.
 * @param {import('@upic/plugin-sdk').UPicFinishDeleteContext} ctx Delete task and HTTP response.
 * @returns {import('@upic/plugin-sdk').UPicDeleteResult} Confirmed deletion marker.
 * @throws {Error} For non-2xx status or XML Error documents; response body is never echoed.
 */
export function finishDelete(ctx) {
  expectStatus(ctx.response, { statuses: [200, 202, 204], label: 'S3' });
  const body = typeof ctx.response.bodyText === 'string' ? ctx.response.bodyText : (ctx.response.body || '');
  if (/<(?:[a-zA-Z0-9_]+:)?Error(?:\s|>)/.test(body)) throw new Error('S3 returned a delete error');
  return { deleted: true };
}
