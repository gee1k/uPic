import { aesGCMOpen, digestBytes, field, hmacBytes, jsonResponse, resultURL, secret, validateFile } from '@upic/plugin-sdk';

/**
 * Demonstrate HMAC over the decoded host-provided SHA-256 digest, not its hex text.
 * This is a synthetic contract, not an authentication scheme for a real provider.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Immutable upload context.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} File upload carrying the demonstration MAC.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  const signature = hmacBytes({ algorithm: 'sha256', key: { value: secret(ctx, 'macKey'), encoding: 'hex' },
    message: { value: ctx.file.sha256, encoding: 'hex' }, encoding: 'base64' });
  return { url: field(ctx, 'endpoint'), method: 'PUT', headers: { 'X-Example-Metadata-MAC': signature }, body: { kind: 'file' }, idempotent: true };
}

/**
 * Authenticate binary response metadata, binding the public URL as AES-GCM AAD.
 * Hash the authenticated bytes directly; invalid UTF-8 is still valid binary data.
 * The synthetic service and plugin must agree on exact URL/AAD bytes and key use.
 * @param {import('@upic/plugin-sdk').UPicFinishContext} ctx Response containing url plus encoded nonce/ciphertext/tag.
 * @returns {import('@upic/plugin-sdk').UPicResult} Public URL and SHA-256 metadata fingerprint as an example remote ID.
 */
export function finishUpload(ctx) {
  const value = jsonResponse(ctx.response, { statuses: [201] });
  const url = resultURL(value.url);
  const encoding = value.encoding;
  if ((encoding !== 'hex' && encoding !== 'base64' && encoding !== 'base64url')
    || typeof value.nonce !== 'string' || typeof value.ciphertext !== 'string' || typeof value.tag !== 'string') {
    throw new Error('Invalid encrypted metadata');
  }
  /** @type {import('@upic/plugin-sdk').UPicAEADBox} */
  const box = { nonce: value.nonce, ciphertext: value.ciphertext, tag: value.tag, encoding };
  const authenticated = aesGCMOpen({ key: { value: secret(ctx, 'metadataKey'), encoding: 'hex' },
    box, aad: { value: url, encoding: 'utf8' } });
  return { url, remoteID: digestBytes({ algorithm: 'sha256', data: { value: authenticated, encoding: 'base64' } }) };
}
