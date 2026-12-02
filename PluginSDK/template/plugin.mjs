/** Example third-party uploader. Replace the request/response contract with your service's API. */
import { field, jsonResponse, resultURL, secret, validateFile } from '@upic/plugin-sdk';

/**
 * Prepare one multipart upload; the native host sends and streams the file.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Immutable task metadata/configuration.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} Sensitive request plan; not safe for logging.
 * @throws {Error} If required configuration or file metadata is invalid.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  return {
    url: resultURL(field(ctx, 'endpoint')),
    method: 'POST',
    headers: { Authorization: `Bearer ${secret(ctx, 'token')}` },
    body: { kind: 'multipart', fileField: 'file', fields: {} },
    idempotent: false,
  };
}

/**
 * Interpret this example service's {url,id} JSON response; adapt it to your actual protocol.
 * @param {import('@upic/plugin-sdk').UPicFinishContext} ctx Original request and received response.
 * @returns {import('@upic/plugin-sdk').UPicResult} Confirmed public HTTPS link and optional non-secret ID.
 * @throws {Error} For unsuccessful/invalid responses without echoing response text.
 */
export function finishUpload(ctx) {
  const data = jsonResponse(ctx.response);
  /** @type {import('@upic/plugin-sdk').UPicResult} */
  const result = { url: resultURL(data.url) };
  if (typeof data.id === 'string' && data.id) result.remoteID = data.id;
  return result;
}
