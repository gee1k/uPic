/** Synthetic RSA signing example. Replace its request/response protocol before real use. */
import { field, jsonResponse, resultURL, rsaSign, validateFile } from '@upic/plugin-sdk';

/**
 * Demonstrate retrieving a multiline PEM without applying HTTP header text rules.
 * This example signs the UTF-8 object key only; it is not any provider's canonical request.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Current immutable upload context.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} A synthetic single-file request.
 * @throws {Error} For absent credentials, invalid PEM or invalid ordinary configuration.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  const privateKeyPEM = ctx.secrets.privateKey;
  if (typeof privateKeyPEM !== 'string' || privateKeyPEM.length === 0) throw new Error('Private key is required');
  const signature = rsaSign({ privateKeyPEM, message: ctx.objectKey, encoding: 'base64' });
  return {
    url: resultURL(field(ctx, 'endpoint')), method: 'PUT',
    headers: { 'X-Example-Signature': signature }, body: { kind: 'file' }, idempotent: false,
  };
}

/**
 * Confirm a hypothetical JSON response, without exposing server bodies or key material in errors.
 * @param {import('@upic/plugin-sdk').UPicFinishContext} ctx Original request and response.
 * @returns {import('@upic/plugin-sdk').UPicResult} Confirmed public result URL.
 */
export function finishUpload(ctx) {
  return { url: resultURL(jsonResponse(ctx.response, { statuses: [201] }).url) };
}
