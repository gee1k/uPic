/**
 * Example community uploader plugin for uPic.
 * Replace the request plan and response parser with your storage provider's API contract.
 */
import { field, jsonResponse, resultURL, secret, validateFile } from '@upic/plugin-sdk';

/**
 * Prepare a multipart upload request. The native uPic host executes the HTTP transfer.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Immutable upload task metadata and user configuration.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} Request plan (may contain secrets; do not log).
 * @throws {Error} If required configuration or file metadata is invalid.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  return {
    url: resultURL(field(ctx, 'endpoint')),
    method: 'POST',
    headers: {
      Authorization: `Bearer ${secret(ctx, 'token')}`,
    },
    body: {
      kind: 'multipart',
      fileField: 'file',
      fields: {},
    },
    idempotent: false,
  };
}

/**
 * Parse the provider's JSON response (`{ url, id }`) into a confirmed public HTTP or HTTPS link.
 * @param {import('@upic/plugin-sdk').UPicFinishContext} ctx Original upload context and HTTP response.
 * @returns {import('@upic/plugin-sdk').UPicResult} Public HTTP or HTTPS URL and optional remote object identifier.
 * @throws {Error} For unsuccessful/invalid responses without echoing response text.
 */
export function finishUpload(ctx) {
  const data = jsonResponse(ctx.response);
  /** @type {import('@upic/plugin-sdk').UPicResult} */
  const result = { url: resultURL(data.url) };
  if (typeof data.id === 'string' && data.id) {
    result.remoteID = data.id;
  }
  return result;
}
