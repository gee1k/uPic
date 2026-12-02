import { aesGCMOpen, decodeUTF8, field, jsonObject, jsonResponse, resultURL, secret, validateFile } from '@upic/plugin-sdk';

/**
 * Prepare a synthetic file upload; this example does not define a real service.
 * The receiving protocol must specify the response key, nonce and authentication rules.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Immutable upload context.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} Host-executed file request.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  return { url: field(ctx, 'endpoint'), method: 'PUT', headers: {}, body: { kind: 'file' }, idempotent: true };
}

/**
 * Authenticate a synthetic AES-GCM response, then strictly decode and parse JSON.
 * A malformed tag, UTF-8 sequence or JSON document is an error. No plaintext is logged.
 * A BOM remains a character and JSON.parse consequently rejects it; no bytes are silently removed.
 * @param {import('@upic/plugin-sdk').UPicFinishContext} ctx Context with encrypted response metadata.
 * @returns {import('@upic/plugin-sdk').UPicResult} Validated public URL and optional remote ID.
 */
export function finishUpload(ctx) {
  const value = jsonResponse(ctx.response, { statuses: [201] });
  const encoding = value.encoding;
  if ((encoding !== 'hex' && encoding !== 'base64' && encoding !== 'base64url')
    || typeof value.nonce !== 'string' || typeof value.ciphertext !== 'string' || typeof value.tag !== 'string') {
    throw new Error('Invalid encrypted metadata');
  }
  /** @type {import('@upic/plugin-sdk').UPicAEADBox} */
  const box = { nonce: value.nonce, ciphertext: value.ciphertext, tag: value.tag, encoding };
  const authenticated = aesGCMOpen({ key: { value: secret(ctx, 'metadataKey'), encoding: 'hex' }, box });
  const plaintext = decodeUTF8(authenticated, { encoding: 'base64' });
  let parsed;
  try { parsed = JSON.parse(plaintext); } catch { throw new Error('Invalid JSON metadata'); }
  const metadata = jsonObject(parsed);
  if (metadata.id !== undefined && typeof metadata.id !== 'string') throw new Error('Invalid metadata ID');
  return { url: resultURL(metadata.url), ...(typeof metadata.id === 'string' ? { remoteID: metadata.id } : {}) };
}
