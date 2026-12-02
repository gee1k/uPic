/** Synthetic metadata signatures only. Define your service's canonical bytes in the plugin. */
import { ecdsaP256Sign, ecdsaP256Verify, field, jsonResponse, resultURL, validateFile } from '@upic/plugin-sdk';

/**
 * Sign the exact UTF-8 object key for this synthetic request contract.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Immutable file metadata and authorized configuration.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} One file request with a P1363/Base64URL signature header.
 * @throws {Error} For missing/invalid credentials or ordinary configuration.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  const privateKeyPEM = ctx.secrets.privateKey;
  if (typeof privateKeyPEM !== 'string' || !privateKeyPEM) throw new Error('Private key is required');
  return { url: resultURL(field(ctx, 'endpoint')), method: 'PUT', body: { kind: 'file' }, idempotent: false,
    headers: { 'X-Example-Signature': ecdsaP256Sign({ privateKeyPEM, message: ctx.objectKey,
      signatureFormat: 'p1363', encoding: 'base64url' }) } };
}

/**
 * Verify the server's signature over the returned URL using a previously configured trusted key.
 * This demonstrates primitive composition, not a standardized response protocol.
 * @param {import('@upic/plugin-sdk').UPicFinishContext} ctx Original configuration and bounded response.
 * @returns {import('@upic/plugin-sdk').UPicResult} Authenticated result URL.
 * @throws {Error} For missing public key, malformed response or failed authentication; does not echo server content.
 */
export function finishUpload(ctx) {
  const object = jsonResponse(ctx.response, { statuses: [201] });
  const publicKeyPEM = ctx.config.responseKey;
  if (typeof publicKeyPEM !== 'string' || !publicKeyPEM) throw new Error('Response public key is required');
  const url = resultURL(object.url);
  if (typeof object.signature !== 'string' || !ecdsaP256Verify({ publicKeyPEM, message: url,
    signature: object.signature, signatureFormat: 'der', encoding: 'base64' })) throw new Error('Response signature is invalid');
  return { url };
}
