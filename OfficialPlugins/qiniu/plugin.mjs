/** @module qiniu Qiniu Kodo form upload restricted to one bucket and object key. */
import { deleteJSONResponse, endpoint, expectStatus, field, jsonResponse, responseBody, resultURL, safePath, trimmedSecret, target, validateFile } from '@upic/plugin-sdk';
import { encodedEntryURI, manageToken, uploadToken } from './signing.mjs';

/**
 * Prepare a Qiniu multipart request with a one-hour, bucket:key-scoped upload token.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Immutable task snapshot.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} Form fields; the host streams the binary file.
 * @throws {Error} For an invalid upload endpoint/bucket or missing credentials.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  const destination = endpoint(field(ctx, 'endpoint').trim());
  if (destination.path) throw new Error('Use a Qiniu upload endpoint without a path');
  const bucket = field(ctx, 'bucket').trim();
  if (bucket.includes(':')) throw new Error('Invalid Qiniu bucket name');
  const expiry = ctx.nowSeconds + 3600;
  const token = uploadToken(trimmedSecret(ctx, 'accessKey'), trimmedSecret(ctx, 'secretKey'), { scope: `${bucket}:${ctx.objectKey}`, deadline: expiry });
  return { url: `${destination.origin}/`, method: 'POST', headers: {},
    body: { kind: 'multipart', fileField: 'file', fields: { key: ctx.objectKey, token } },
    idempotent: true, expiresAt: expiry, resultURL: target(field(ctx, 'publicBaseURL').trim(), ctx.objectKey).url };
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

/** @param {string} uploadURL Configured Qiniu upload endpoint. */
function managementHost(uploadURL) {
  const { host } = endpoint(uploadURL.trim());
  const region = /^upload-([a-z0-9-]+)\.qiniup\.com$/.exec(host)?.[1];
  return region && region !== 'z0' ? 'rs-' + region + '.qiniuapi.com' : 'rs.qiniuapi.com';
}

/**
 * Prepare a Qiniu RS Delete request using a Qiniu V2 management access token.
 * @param {import('@upic/plugin-sdk').UPicDeleteContext} ctx Immutable delete task snapshot.
 * @returns {import('@upic/plugin-sdk').UPicPreparedDelete} Signed POST request to Qiniu RS delete API.
 * @throws {Error} For invalid bucket, missing remote key, or missing credentials.
 */
export function prepareDelete(ctx) {
  const key = safePath(ctx.record?.remoteKey || ctx.record?.remoteID || '');
  const bucket = field(ctx, 'bucket').trim();
  if (bucket.includes(':')) throw new Error('Invalid Qiniu bucket name');
  const path = `/delete/${encodedEntryURI(bucket, key)}`;
  const host = managementHost(field(ctx, 'endpoint'));
  const authorization = manageToken(trimmedSecret(ctx, 'accessKey'), trimmedSecret(ctx, 'secretKey'),
    { method: 'POST', path, host });
  return {
    method: 'POST',
    url: `https://${host}${path}`,
    headers: { Host: host, Authorization: authorization },
  };
}

/**
 * Validate Qiniu RS Delete response without echoing server bodies.
 * @param {import('@upic/plugin-sdk').UPicFinishDeleteContext} ctx Delete task and HTTP response.
 * @returns {import('@upic/plugin-sdk').UPicDeleteResult} Confirmed deletion marker.
 * @throws {Error} For non-2xx HTTP status or JSON error payload.
 */
export function finishDelete(ctx) {
  expectStatus(ctx.response, { statuses: [200, 204], label: 'Qiniu' });
  if (responseBody(ctx.response).trim()) {
    const data = deleteJSONResponse(ctx.response, { statuses: [200], label: 'Qiniu' });
    if (data.error) throw new Error('Qiniu returned a delete error');
  }
  return { deleted: true };
}
