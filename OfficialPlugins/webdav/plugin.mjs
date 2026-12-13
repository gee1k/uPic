/** @module webdav WebDAV (RFC 4918) PUT, MKCOL preflight, and DELETE implementation. */
import { base64, encodePath, endpoint, expectStatus, field, resultURL, safePath, secret, target, validateFile } from '@upic/plugin-sdk';

const MAX_PREFLIGHT_STEPS = 16;

/**
 * Construct an RFC 7617 HTTP Basic Authorization header from configured credentials.
 * @param {Pick<import('@upic/plugin-sdk').UPicContext, 'secrets'>} ctx Task or delete context.
 * @returns {string} Basic authorization header value.
 */
function basicAuthHeader(ctx) {
  const username = secret(ctx, 'username');
  if (username.includes(':')) throw new Error('WebDAV username cannot contain a colon');
  const password = secret(ctx, 'password');
  return `Basic ${base64(`${username}:${password}`)}`;
}

/**
 * Build ordered WebDAV MKCOL preflight requests for every parent directory of an object key.
 * @param {string} baseURL Configured WebDAV endpoint URL.
 * @param {string} key Validated decoded object key.
 * @param {string} authorization HTTP Basic Authorization header.
 * @returns {import('@upic/plugin-sdk').UPicPreflightRequest[]} Ordered MKCOL requests.
 */
function buildMKCOLPreflight(baseURL, key, authorization) {
  const base = endpoint(baseURL);
  const segments = key.split('/');
  segments.pop();
  const dirs = segments.filter(part => part.length > 0);
  if (dirs.length > MAX_PREFLIGHT_STEPS) {
    throw new Error('WebDAV directory nesting exceeds 16 levels');
  }
  /** @type {import('@upic/plugin-sdk').UPicPreflightRequest[]} */
  const requests = [];
  let prefix = base.path;
  for (const dir of dirs) {
    prefix = `${prefix}/${dir}`;
    requests.push({
      method: 'MKCOL',
      url: `${base.origin}${encodePath(prefix)}/`,
      headers: { Authorization: authorization },
    });
  }
  return requests;
}

/**
 * Prepare a WebDAV PUT upload with Basic auth and optional MKCOL parent directory creation.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Immutable upload task snapshot.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} Idempotent PUT request with optional MKCOL preflight.
 * @throws {Error} For invalid endpoint/public URL, credentials, key, or excessive nesting.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  const endpointURL = field(ctx, 'endpoint');
  const authorization = basicAuthHeader(ctx);
  const destination = target(endpointURL, ctx.objectKey);
  const createDirs = ctx.config.createDirectories !== 'false';
  const preflight = createDirs ? buildMKCOLPreflight(endpointURL, ctx.objectKey, authorization) : [];
  /** @type {import('@upic/plugin-sdk').UPicPreparedUpload} */
  const prepared = {
    url: destination.url,
    method: 'PUT',
    headers: { Authorization: authorization, 'Content-Type': ctx.file.mimeType },
    body: { kind: 'file' },
    idempotent: true,
    resultURL: target(field(ctx, 'publicBaseURL').trim(), ctx.objectKey, { allowHTTP: true }).url,
  };
  if (preflight.length) prepared.preflight = preflight;
  return prepared;
}

/**
 * Confirm WebDAV PUT success (HTTP 200, 201 Created, or 204 No Content).
 * @param {import('@upic/plugin-sdk').UPicFinishContext} ctx Task, prepared request, and response.
 * @returns {import('@upic/plugin-sdk').UPicResult} Configured public URL and object key.
 * @throws {Error} For unexpected HTTP status or unsafe public URL.
 */
export function finishUpload(ctx) {
  expectStatus(ctx.response, { statuses: [200, 201, 204], label: 'WebDAV' });
  return { url: resultURL(ctx.prepared.resultURL), remoteID: ctx.objectKey };
}

/**
 * Prepare a WebDAV DELETE request for a previously uploaded object key.
 * @param {import('@upic/plugin-sdk').UPicDeleteContext} ctx Immutable delete task snapshot.
 * @returns {import('@upic/plugin-sdk').UPicPreparedDelete} Authenticated DELETE request.
 * @throws {Error} For missing key, invalid endpoint, or missing credentials.
 */
export function prepareDelete(ctx) {
  const key = safePath(ctx.record?.remoteKey || ctx.record?.remoteID || '');
  const destination = target(field(ctx, 'endpoint'), key);
  return {
    method: 'DELETE',
    url: destination.url,
    headers: { Authorization: basicAuthHeader(ctx) },
  };
}

/**
 * Confirm WebDAV DELETE success (HTTP 200, 202, or 204).
 * @param {import('@upic/plugin-sdk').UPicFinishDeleteContext} ctx Delete task and HTTP response.
 * @returns {import('@upic/plugin-sdk').UPicDeleteResult} Confirmed deletion marker.
 * @throws {Error} For failed HTTP status; never reflects response bodies.
 */
export function finishDelete(ctx) {
  expectStatus(ctx.response, { statuses: [200, 202, 204], label: 'WebDAV' });
  return { deleted: true };
}
