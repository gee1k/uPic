/** @module oss/signing Private Alibaba OSS V4 canonicalization and signing. */
import { digest, hmac, text } from '@upic/plugin-sdk';

/**
 * Canonicalize the content headers and x-oss headers chosen by this plugin.
 * @param {Record<string, string>} headers Headers to include, excluding Authorization.
 * @returns {string} Lowercase sorted header lines, including their final newline.
 */
function canonicalHeaders(headers) {
  /** @type {Record<string, string>} */
  const values = {};
  for (const name of Object.keys(headers)) {
    const lower = name.toLowerCase();
    if (Object.prototype.hasOwnProperty.call(values, lower)) throw new Error('Duplicate header');
    values[lower] = text(headers[name], 'header').trim().replace(/ +/g, ' ');
  }
  return Object.keys(values).sort().map(name => `${name}:${values[name]}\n`).join('');
}

/**
 * Derive the OSS-specific V4 key; its prefix and scope are independent of AWS.
 * @param {string} secretKey AccessKeySecret.
 * @param {string} date YYYYMMDD scope date.
 * @param {string} region OSS signing region.
 * @returns {string} Raw signing key encoded as hexadecimal.
 */
function signingKey(secretKey, date, region) {
  let key = hmac({ algorithm: 'sha256', key: `aliyun_v4${secretKey}`, message: date });
  key = hmac({ algorithm: 'sha256', key, message: region, keyEncoding: 'hex' });
  key = hmac({ algorithm: 'sha256', key, message: 'oss', keyEncoding: 'hex' });
  return hmac({ algorithm: 'sha256', key, message: 'aliyun_v4_request', keyEncoding: 'hex' });
}

/**
 * Sign one OSS V4 request using UNSIGNED-PAYLOAD and the selected headers.
 * path must include /bucket even when the wire URL uses a bucket-specific hostname.
 * @param {{method: string, path: string, query?: string, headers: Record<string,string>, additionalHeaders?: string[], timestamp: string, region: string, accessKey: string, secretKey: string}} input Exact OSS signing material.
 * @returns {{authorization: string, canonical: string, stringToSign: string, signature: string}} Sensitive output retained only for the task.
 */
export function signRequest(input) {
  const headers = canonicalHeaders(input.headers);
  const additional = (input.additionalHeaders || []).slice().sort().join(';');
  const canonical = [input.method, input.path, input.query || '', headers, additional, 'UNSIGNED-PAYLOAD'].join('\n');
  const date = input.timestamp.slice(0, 8);
  const scope = `${date}/${input.region}/oss/aliyun_v4_request`;
  const stringToSign = ['OSS4-HMAC-SHA256', input.timestamp, scope, digest('sha256', canonical)].join('\n');
  const signature = hmac({ algorithm: 'sha256', key: signingKey(input.secretKey, date, input.region), message: stringToSign, keyEncoding: 'hex' });
  return {
    authorization: `OSS4-HMAC-SHA256 Credential=${input.accessKey}/${scope}${additional ? `,AdditionalHeaders=${additional}` : ''},Signature=${signature}`,
    canonical, stringToSign, signature,
  };
}
