/** Synthetic password-derived metadata authentication; replace the protocol before real use. */
import { aesGCMOpen, decodeUTF8, field, hkdfSHA256, hmacBytes, jsonResponse, jsonObject, pbkdf2SHA256, resultURL, validateFile } from '@upic/plugin-sdk';

/**
 * Derive an ephemeral 32-byte protocol key, without saving it into prepared state or history.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Authorized password and protocol parameters.
 * @param {'request-mac' | 'response-aead'} purpose Separate synthetic protocol key contexts.
 * @returns {{value: string, encoding: 'hex'}} Encoded key for in-memory primitive composition.
 * @throws {Error} For missing credentials, noninteger iteration text or invalid KDF parameters.
 */
function metadataKey(ctx, purpose) {
  const password = ctx.secrets.password;
  if (typeof password !== 'string' || !password) throw new Error('Protocol password is required');
  const iterationText = field(ctx, 'iterations');
  if (!/^[1-9][0-9]{0,6}$/.test(iterationText)) throw new Error('Invalid protocol iteration count');
  const base = pbkdf2SHA256({ password: { value: password, encoding: 'utf8' },
    salt: { value: field(ctx, 'salt'), encoding: 'hex' }, iterations: Number(iterationText), length: 32 });
  return { value: hkdfSHA256({ inputKeyMaterial: { value: base, encoding: 'hex' },
    info: { value: 'example.password-metadata/' + purpose + '/v1', encoding: 'utf8' }, length: 32 }), encoding: 'hex' };
}

/**
 * Sign the object key as required by this synthetic request contract.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Immutable upload context.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} One file upload with a derived-key HMAC.
 * @throws {Error} For invalid configuration or password derivation limits.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  return { url: resultURL(field(ctx, 'endpoint')), method: 'PUT', body: { kind: 'file' }, idempotent: false,
    headers: { 'X-Example-MAC': hmacBytes({ algorithm: 'sha256', key: metadataKey(ctx, 'request-mac'),
      message: { value: ctx.objectKey, encoding: 'utf8' }, encoding: 'base64' }) } };
}

/**
 * Authenticate/decrypt a bounded synthetic response box before parsing its UTF-8 JSON.
 * @param {import('@upic/plugin-sdk').UPicFinishContext} ctx Original credentials and current response.
 * @returns {import('@upic/plugin-sdk').UPicResult} Authenticated result URL.
 * @throws {Error} For malformed response, authentication failure, invalid JSON or result URL; never echoes password/plaintext.
 */
export function finishUpload(ctx) {
  const response = jsonResponse(ctx.response, { statuses: [201] });
  if (typeof response.nonce !== 'string' || typeof response.ciphertext !== 'string' || typeof response.tag !== 'string') {
    throw new Error('Invalid encrypted metadata response');
  }
  const plaintext = aesGCMOpen({ key: metadataKey(ctx, 'response-aead'), box: {
    nonce: response.nonce, ciphertext: response.ciphertext, tag: response.tag, encoding: 'base64' }, encoding: 'base64' });
  let object;
  try { object = jsonObject(JSON.parse(decodeUTF8(plaintext, { encoding: 'base64' }))); }
  catch { throw new Error('Invalid decrypted metadata JSON'); }
  return { url: resultURL(object.url) };
}
