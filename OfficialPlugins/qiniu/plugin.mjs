/** @module qiniu Qiniu Kodo form upload restricted to one bucket and object key. */
import { endpoint, field, jsonResponse, resultURL, secret, target, validateFile } from '@upic/plugin-sdk';
import { uploadToken } from './signing.mjs';

/**
 * Prepare a Qiniu multipart request with a one-hour, bucket:key-scoped upload token.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Immutable task snapshot.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} Form fields; the host streams the binary file.
 * @throws {Error} For an invalid upload endpoint/bucket or missing credentials.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  const destination = endpoint(field(ctx, 'endpoint'));
  if (destination.path) throw new Error('Use a Qiniu upload endpoint without a path');
  const bucket = field(ctx, 'bucket');
  if (bucket.includes(':')) throw new Error('Invalid Qiniu bucket name');
  const expiry = ctx.nowSeconds + 3600;
  const token = uploadToken(secret(ctx, 'accessKey'), secret(ctx, 'secretKey'), { scope: `${bucket}:${ctx.objectKey}`, deadline: expiry });
  return { url: `${destination.origin}/`, method: 'POST', headers: {},
    body: { kind: 'multipart', fileField: 'file', fields: { key: ctx.objectKey, token } },
    idempotent: true, expiresAt: expiry, resultURL: target(field(ctx, 'publicBaseURL'), ctx.objectKey).url };
}

/**
 * Require Qiniu to confirm this exact key and return its content hash before accepting success.
 * @param {import('@upic/plugin-sdk').UPicFinishContext} ctx Original task, request, and server response.
 * @returns {import('@upic/plugin-sdk').UPicResult} Configured public URL and confirmed object key.
 * @throws {Error} For HTTP/JSON errors, mismatched keys, or missing content hash; never echoes the body.
 */
export function finishUpload(ctx) {
  const data = jsonResponse(ctx.response, { label: 'Qiniu' });
  if (data.error || data.key !== ctx.objectKey || typeof data.hash !== 'string' || !data.hash) throw new Error('Qiniu did not confirm the expected object');
  return { url: resultURL(ctx.prepared.resultURL), remoteID: data.key };
}
