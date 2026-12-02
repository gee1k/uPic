/** @module s3 Amazon S3 / compatible single-request PutObject implementation. */
import { expectStatus, field, hexBase64, optionalSecret, resultURL, secret, target, utcTimestamp, validateFile } from '@upic/plugin-sdk';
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
  const destination = target(field(ctx, 'endpoint'), ctx.objectKey);
  /** @type {Record<string, string>} */
  const headers = { host: destination.host, 'content-type': ctx.file.mimeType, 'content-md5': hexBase64(ctx.file.md5),
    'x-amz-date': utcTimestamp(ctx.nowSeconds), 'x-amz-content-sha256': ctx.file.sha256 };
  const token = optionalSecret(ctx, 'sessionToken');
  if (token) headers['x-amz-security-token'] = token;
  headers.authorization = signRequest({ method: 'PUT', path: destination.path, headers,
    payloadHash: ctx.file.sha256, timestamp: headers['x-amz-date'],
    region: field(ctx, 'region', 'us-east-1'), accessKey: secret(ctx, 'accessKey'),
    secretKey: secret(ctx, 'secretKey') }).authorization;
  return { url: destination.url, method: 'PUT', headers, body: { kind: 'file' },
    idempotent: true, expiresAt: ctx.nowSeconds + 900, resultURL: target(field(ctx, 'publicBaseURL'), ctx.objectKey).url };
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
