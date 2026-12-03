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

/**
 * Encode Qiniu's `bucket:key` entry identifier using URL-safe Base64 preserving padding.
 * @param {string} bucket Qiniu bucket name.
 * @param {string} key Decoded object key.
 * @returns {string} EncodedEntryURI suitable for Qiniu RS management paths.
 */
export function encodedEntryURI(bucket, key) {
  return urlBase64(base64(`${bucket}:${key}`));
}

/**
 * Sign a Qiniu Kodo V2 management request (`Authorization: Qiniu <AccessKey>:<EncodedSign>`).
 * @param {string} accessKey Qiniu access key.
 * @param {string} secretKey Qiniu secret key.
 * @param {{method: string, path: string, query?: string, host: string, contentType?: string, body?: string}} input Exact management request material.
 * @returns {string} Authorization header value for Qiniu RS APIs.
 */
export function manageToken(accessKey, secretKey, input) {
  const query = input.query ? `?${input.query}` : '';
  let signing = `${input.method.toUpperCase()} ${input.path}${query}\nHost: ${input.host}`;
  if (input.contentType && input.contentType !== 'application/octet-stream') {
    signing += `\nContent-Type: ${input.contentType}`;
  }
  signing += '\n\n';
  if (input.body && input.contentType && input.contentType !== 'application/octet-stream') {
    signing += input.body;
  }
  const signature = urlBase64(hmac({ algorithm: 'sha1', key: secretKey, message: signing, encoding: 'base64' }));
  return `Qiniu ${accessKey}:${signature}`;
}
