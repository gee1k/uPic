/** @module s3/signing Private AWS Signature V4 implementation for this plugin. */
import { digest, hmac, text } from '@upic/plugin-sdk';

/**
 * Normalize the exact headers this S3 request signs; reject case-insensitive duplicates.
 * @param {Record<string, string>} headers Request headers excluding Authorization.
 * @returns {{names: string, text: string}} Sorted signed names and newline-terminated canonical headers.
 */
function canonicalHeaders(headers) {
  /** @type {Record<string, string>} */
  const values = {};
  for (const name of Object.keys(headers)) {
    const lower = name.toLowerCase();
    if (Object.prototype.hasOwnProperty.call(values, lower)) throw new Error('Duplicate header');
    values[lower] = text(headers[name], 'header').trim().replace(/ +/g, ' ');
  }
  const names = Object.keys(values).sort();
  return { names: names.join(';'), text: names.map(name => `${name}:${values[name]}\n`).join('') };
}

/**
 * Derive the S3 daily signing key using raw bytes at each HMAC step.
 * @param {string} secretKey Secret access key.
 * @param {string} date YYYYMMDD scope date.
 * @param {string} region Signing region; R2 uses auto.
 * @returns {string} Binary signing key represented as lowercase hexadecimal.
 */
function signingKey(secretKey, date, region) {
  let key = hmac({ algorithm: 'sha256', key: `AWS4${secretKey}`, message: date });
  key = hmac({ algorithm: 'sha256', key, message: region, keyEncoding: 'hex' });
  key = hmac({ algorithm: 'sha256', key, message: 's3', keyEncoding: 'hex' });
  return hmac({ algorithm: 'sha256', key, message: 'aws4_request', keyEncoding: 'hex' });
}

/**
 * Sign an S3 request with AWS Signature V4. Exported only for this plugin and vector tests.
 * The caller supplies an encoded path and already-canonical query; paths are not normalized.
 * @param {{method: string, path: string, query?: string, headers: Record<string,string>, payloadHash: string, timestamp: string, region: string, accessKey: string, secretKey: string}} input Exact request material.
 * @returns {{authorization: string, canonical: string, stringToSign: string, signature: string}} Sensitive signing output; never log it.
 */
export function signRequest(input) {
  const headers = canonicalHeaders(input.headers);
  const canonical = [input.method, input.path, input.query || '', headers.text, headers.names, input.payloadHash].join('\n');
  const date = input.timestamp.slice(0, 8);
  const scope = `${date}/${input.region}/s3/aws4_request`;
  const stringToSign = ['AWS4-HMAC-SHA256', input.timestamp, scope, digest('sha256', canonical)].join('\n');
  const signature = hmac({ algorithm: 'sha256', key: signingKey(input.secretKey, date, input.region), message: stringToSign, keyEncoding: 'hex' });
  return {
    authorization: `AWS4-HMAC-SHA256 Credential=${input.accessKey}/${scope},SignedHeaders=${headers.names},Signature=${signature}`,
    canonical, stringToSign, signature,
  };
}
