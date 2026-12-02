/** @module qiniu/signing Private Qiniu upload policy/token encoding. */
import { base64, hmac, urlBase64 } from '@upic/plugin-sdk';

/**
 * Create a Qiniu upload token over exact UTF-8 JSON policy bytes, preserving Base64 padding.
 * This plugin uses a bucket:key scope and a short deadline; it does not request account-wide access.
 * @param {string} accessKey Qiniu access key.
 * @param {string} secretKey Qiniu secret key.
 * @param {{scope: string, deadline: number, returnBody?: string}} policy Upload policy; insertion order determines signed JSON bytes.
 * @returns {string} Sensitive upload token, consumed only by the prepared multipart request.
 */
export function uploadToken(accessKey, secretKey, policy) {
  const encoded = urlBase64(base64(JSON.stringify(policy)));
  const signature = urlBase64(hmac({ algorithm: 'sha1', key: secretKey, message: encoded, encoding: 'base64' }));
  return `${accessKey}:${signature}:${encoded}`;
}
