/** @module oss Alibaba Cloud OSS V4 PutObject, with host-computed Content-MD5. */
import { endpoint, expectStatus, field, hexBase64, optionalSecret, resultURL, secret, target, utcTimestamp, validateFile } from '@upic/plugin-sdk';
import { signRequest } from './signing.mjs';

/**
 * Prepare OSS PutObject with bucket-inclusive canonical URI and an optional STS token.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Immutable upload task snapshot.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} Signed file request with a 15-minute start deadline.
 * @throws {Error} For invalid bucket/endpoint, metadata, or missing credentials.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  const base = field(ctx, 'endpoint'), bucket = field(ctx, 'bucket');
  if (endpoint(base).path || !/^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$/.test(bucket)) throw new Error('Use an OSS bucket endpoint and a valid bucket name');
  const destination = target(base, ctx.objectKey);
  /** @type {Record<string, string>} */
  const headers = { 'content-type': ctx.file.mimeType, 'content-md5': hexBase64(ctx.file.md5),
    'x-oss-date': utcTimestamp(ctx.nowSeconds), 'x-oss-content-sha256': 'UNSIGNED-PAYLOAD' };
  const token = optionalSecret(ctx, 'sessionToken');
  if (token) headers['x-oss-security-token'] = token;
  headers.authorization = signRequest({ method: 'PUT', path: `/${bucket}${destination.path}`,
    headers, timestamp: headers['x-oss-date'], region: field(ctx, 'region'),
    accessKey: secret(ctx, 'accessKey'), secretKey: secret(ctx, 'secretKey') }).authorization;
  return { url: destination.url, method: 'PUT', headers, body: { kind: 'file' },
    idempotent: true, expiresAt: ctx.nowSeconds + 900, resultURL: target(field(ctx, 'publicBaseURL'), ctx.objectKey).url };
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
