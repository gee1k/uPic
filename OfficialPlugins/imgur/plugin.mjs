/** @module imgur Imgur image upload using an existing client ID or account access token. */
import { field, jsonObject, jsonResponse, resultURL, secret, validateFile } from '@upic/plugin-sdk';

/**
 * Prepare an Imgur image form upload with exactly the selected authentication mode.
 * This plugin does not obtain or refresh OAuth tokens.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Immutable upload task snapshot.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} Non-idempotent image request with host-owned multipart boundary.
 * @throws {Error} For non-image files, unknown authentication modes or missing selected credentials.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  if (!ctx.file.mimeType.startsWith('image/')) throw new Error('This Imgur plugin accepts images only');
  const mode = field(ctx, 'authMode', 'clientID');
  if (mode !== 'clientID' && mode !== 'accessToken') throw new Error('Unknown Imgur authentication mode');
  const authorization = mode === 'accessToken' ? `Bearer ${secret(ctx, 'accessToken')}` : `Client-ID ${secret(ctx, 'clientID')}`;
  return { url: 'https://api.imgur.com/3/image', method: 'POST', headers: { Authorization: authorization },
    body: { kind: 'multipart', fileField: 'image', fields: { type: 'file', name: ctx.file.name } }, idempotent: false };
}

/**
 * Require Imgur's explicit success confirmation and image ID; never persist anonymous deletehash.
 * @param {import('@upic/plugin-sdk').UPicFinishContext} ctx Original task and host response.
 * @returns {import('@upic/plugin-sdk').UPicResult} Direct image link and non-secret image ID.
 * @throws {Error} For HTTP/JSON/provider errors or unsafe result URLs, without reflecting response bodies.
 */
export function finishUpload(ctx) {
  const data = jsonResponse(ctx.response, { label: 'Imgur' });
  if (data.success !== true || !data.data) throw new Error('Imgur did not confirm the upload');
  const image = jsonObject(data.data, 'Imgur');
  if (typeof image.id !== 'string' || !image.id) throw new Error('Imgur did not confirm the upload');
  return { url: resultURL(image.link), remoteID: image.id };
}
