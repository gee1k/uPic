/** @module see S.EE public-file upload with an existing API key. */
import { jsonObject, jsonResponse, resultURL, secret, text, validateFile } from '@upic/plugin-sdk';

/**
 * Prepare one public multipart upload; S.EE expects the raw API key, not a Bearer prefix.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Immutable task snapshot.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} Non-idempotent request; uncertain transfers must not auto-retry.
 * @throws {Error} For missing API key or unsafe metadata/configuration values.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  /** @type {Record<string, string>} */
  const fields = { is_private: '0' };
  if (ctx.config.domain) fields.domain = text(ctx.config.domain, 'domain');
  return { url: 'https://s.ee/api/v1/file/upload', method: 'POST', headers: { Authorization: secret(ctx, 'apiKey') },
    body: { kind: 'multipart', fileField: 'file', fields }, idempotent: false };
}

/**
 * Accept S.EE's code=0 response and retain data.url, never its share page or deletion credential.
 * @param {import('@upic/plugin-sdk').UPicFinishContext} ctx Task, prepared request, and server response.
 * @returns {import('@upic/plugin-sdk').UPicResult} Direct file URL plus optional provider file ID.
 * @throws {Error} For HTTP/JSON/provider errors or unsafe URLs; response text is never exposed.
 */
export function finishUpload(ctx) {
  const data = jsonResponse(ctx.response, { label: 'S.EE' });
  if (data.code !== 0 || !data.data) throw new Error('S.EE did not confirm the upload');
  const file = jsonObject(data.data, 'S.EE');
  /** @type {import('@upic/plugin-sdk').UPicResult} */
  const result = { url: resultURL(file.url) };
  if (file.file_id !== undefined && file.file_id !== null) {
    if (!(typeof file.file_id === 'string' && file.file_id.length > 0)
        && !(typeof file.file_id === 'number' && Number.isSafeInteger(file.file_id))) throw new Error('S.EE returned an invalid file ID');
    result.remoteID = String(file.file_id);
  }
  return result;
}
