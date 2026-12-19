/** @module lsky Lsky Pro v2 API upload and remote-delete implementation. */
import { deleteJSONResponse, encode, encodePath, endpoint, expectStatus, field, jsonObject, jsonResponse, responseBody, resultURL, trimmedSecret, text, validateFile } from '@upic/plugin-sdk';

/**
 * Resolve the Lsky Pro v2 API v1 base URL from the configured site root.
 * Accepts optional subpath deployments and strips accidental /api/v1(/upload) suffixes.
 * @param {string} rawBase Configured HTTP or HTTPS base URL.
 * @returns {string} Canonical API v1 base URL without a trailing slash.
 */
function apiBase(rawBase) {
  const parsed = endpoint(rawBase);
  const basePath = parsed.path.replace(/\/api\/v1(?:\/upload)?$/, '');
  return `${parsed.origin}${basePath ? encodePath(basePath) : ''}/api/v1`;
}

/**
 * Build the Bearer Authorization header, gracefully stripping an accidental Bearer prefix.
 * @param {Pick<import('@upic/plugin-sdk').UPicContext, 'secrets'>} ctx Task or delete context.
 * @returns {string} Bearer authorization header value.
 */
function bearerHeader(ctx) {
  const token = text(trimmedSecret(ctx, 'token').replace(/^Bearer\s+/i, '').trim(), 'token');
  return `Bearer ${token}`;
}

/**
 * Prepare a Lsky Pro v2 multipart upload request (`POST /api/v1/upload`).
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Immutable task snapshot.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} Non-idempotent multipart upload plan.
 * @throws {Error} For invalid endpoint, token, strategy_id, or file metadata.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  /** @type {Record<string, string>} */
  const fields = {};
  const rawStrategy = ctx.config.strategyId;
  if (rawStrategy !== undefined && rawStrategy.trim() !== '') {
    const strategy = text(rawStrategy.trim(), 'strategyId');
    if (!/^[1-9]\d*$/.test(strategy)) throw new Error('Lsky Pro strategy_id must be a positive integer');
    fields.strategy_id = strategy;
  }
  return {
    url: `${apiBase(field(ctx, 'endpoint'))}/upload`,
    method: 'POST',
    headers: { Accept: 'application/json', Authorization: bearerHeader(ctx) },
    body: { kind: 'multipart', fileField: 'file', fields },
    idempotent: false,
  };
}

/**
 * Confirm Lsky Pro v2 upload success and return the public image URL plus server-assigned key.
 * @param {import('@upic/plugin-sdk').UPicFinishContext} ctx Original task, prepared request, and response.
 * @returns {import('@upic/plugin-sdk').UPicResult} Public HTTP or HTTPS URL and optional Lsky image key.
 * @throws {Error} For HTTP/JSON errors, status !== true, or invalid URL; never echoes raw body.
 */
export function finishUpload(ctx) {
  const payload = jsonResponse(ctx.response, { label: 'Lsky Pro' });
  if (payload.status !== true || !payload.data) throw new Error('Lsky Pro did not confirm the upload');
  const data = jsonObject(payload.data, 'Lsky Pro');
  const links = data.links !== undefined && data.links !== null ? jsonObject(data.links, 'Lsky Pro') : null;
  const candidateURL = links && typeof links.url === 'string' && links.url ? links.url : data.url;
  /** @type {import('@upic/plugin-sdk').UPicResult} */
  const result = { url: resultURL(candidateURL) };
  if (data.key !== undefined && data.key !== null) {
    const key = text(data.key, 'Lsky Pro image key');
    if (key.includes('/') || key === '.' || key === '..') throw new Error('Lsky Pro returned an invalid image key');
    result.remoteID = key;
  }
  return result;
}

/**
 * Prepare a Lsky Pro v2 remote-delete request (`DELETE /api/v1/images/{key}`).
 * @param {import('@upic/plugin-sdk').UPicDeleteContext} ctx Immutable delete task snapshot.
 * @returns {import('@upic/plugin-sdk').UPicPreparedDelete} Authenticated DELETE request.
 * @throws {Error} For missing image key, invalid endpoint, or missing token.
 */
export function prepareDelete(ctx) {
  const key = text(ctx.record?.remoteID || ctx.record?.remoteKey, 'Lsky Pro image key');
  if (key.includes('/') || key === '.' || key === '..') throw new Error('Invalid Lsky Pro image key');
  return {
    method: 'DELETE',
    url: `${apiBase(field(ctx, 'endpoint'))}/images/${encode(key)}`,
    headers: { Accept: 'application/json', Authorization: bearerHeader(ctx) },
  };
}

/**
 * Confirm Lsky Pro v2 deletion success without reflecting server bodies in errors.
 * @param {import('@upic/plugin-sdk').UPicFinishDeleteContext} ctx Delete task and HTTP response.
 * @returns {import('@upic/plugin-sdk').UPicDeleteResult} Confirmed deletion marker.
 * @throws {Error} For failed status, invalid JSON, or status !== true.
 */
export function finishDelete(ctx) {
  expectStatus(ctx.response, { statuses: [200, 204], label: 'Lsky Pro' });
  if (ctx.response.status === 204 && !responseBody(ctx.response).trim()) return { deleted: true };
  const payload = deleteJSONResponse(ctx.response, { statuses: [200], label: 'Lsky Pro' });
  if (payload.status !== true) throw new Error('Lsky Pro did not confirm the deletion');
  return { deleted: true };
}
