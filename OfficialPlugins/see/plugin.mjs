/** @module see S.EE public-file upload with an existing API key. */
import { jsonObject, jsonResponse, resultURL, secret, text, validateFile } from '@upic/plugin-sdk';

/**
 * Normalize an optional S.EE share domain (bare hostname, stripping accidental scheme or trailing slash).
 * @param {string | undefined} raw Configured domain value.
 * @returns {string | undefined} Validated bare share domain, or undefined when omitted or whitespace-only.
 * @throws {Error} For control characters or non-hostname values (whitespace, path, query, fragment).
 */
function shareDomain(raw) {
  if (raw === undefined || raw === '') return undefined;
  const trimmed = text(raw, 'domain').trim();
  if (!trimmed) return undefined;
  const normalized = trimmed.replace(/^https?:\/\//i, '').replace(/\/+$/, '');
  if (!normalized || /[\s/?#\\@]/.test(normalized) || normalized.includes('..')) {
    throw new Error('Invalid S.EE share domain');
  }
  return text(normalized, 'domain');
}

/**
 * Prepare one public multipart upload; S.EE expects the raw API key, not a Bearer prefix.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Immutable task snapshot.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} Non-idempotent request; uncertain transfers must not auto-retry.
 * @throws {Error} For missing API key or unsafe metadata/configuration values.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  const apiKey = text(secret(ctx, 'apiKey').trim().replace(/^Bearer\s+/i, '').trim(), 'apiKey');
  /** @type {Record<string, string>} */
  const fields = { is_private: '0' };
  const domain = shareDomain(ctx.config.domain);
  if (domain) fields.domain = domain;
  return {
    url: 'https://s.ee/api/v1/file/upload',
    method: 'POST',
    headers: { Accept: 'application/json', Authorization: apiKey },
    body: { kind: 'multipart', fileField: 'file', fields },
    idempotent: false,
  };
}

/**
 * Accept S.EE's code=200 response and retain data.url, never its share page or deletion credential.
 * @param {import('@upic/plugin-sdk').UPicFinishContext} ctx Task, prepared request, and server response.
 * @returns {import('@upic/plugin-sdk').UPicResult} Direct file URL plus optional provider file ID.
 * @throws {Error} For HTTP/JSON/provider errors or unsafe URLs; response text is never exposed.
 */
export function finishUpload(ctx) {
  const data = jsonResponse(ctx.response, { label: 'S.EE' });
  if (data.code !== 200 || data.success === false || !data.data) {
    throw new Error('S.EE did not confirm the upload');
  }
  const file = jsonObject(data.data, 'S.EE');
  /** @type {import('@upic/plugin-sdk').UPicResult} */
  const result = { url: resultURL(file.url) };
  if (file.file_id !== undefined && file.file_id !== null) {
    if (!(typeof file.file_id === 'string' && file.file_id.length > 0)
        && !(typeof file.file_id === 'number' && Number.isSafeInteger(file.file_id))) {
      throw new Error('S.EE returned an invalid file ID');
    }
    result.remoteID = String(file.file_id);
  }
  return result;
}
