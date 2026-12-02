/** @module cos/signing Private Tencent COS XML API signing; not an S3 signing variant. */
import { digest, encode, hmac, text } from '@upic/plugin-sdk';

/**
 * Encode COS header/query pairs, sorting lowercase encoded names but retaining value case.
 * @param {Record<string, string>} values Header or query dictionary.
 * @returns {{names: string, text: string}} Semicolon-delimited names and ampersand-delimited pairs.
 * @throws {Error} For case-insensitive duplicate names or unsafe values.
 */
function canonicalPairs(values) {
  const seen = new Set();
  const entries = Object.keys(values).map(name => {
    const key = encode(name).toLowerCase();
    if (seen.has(key)) throw new Error('Duplicate header or query name');
    seen.add(key);
    return [key, encode(text(values[name], 'request value'))];
  });
  entries.sort((a, b) => a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0);
  return { names: entries.map(item => item[0]).join(';'), text: entries.map(item => `${item[0]}=${item[1]}`).join('&') };
}

/**
 * Construct the COS HTTP string from a decoded path, unlike the encoded wire path.
 * @param {{method: string, rawPath: string, headers: Record<string,string>, query?: Record<string,string>}} input Request fields.
 * @returns {{headers: string, query: string, text: string}} Signed name lists and canonical request with a final newline.
 */
export function canonicalRequest(input) {
  const headers = canonicalPairs(input.headers), query = canonicalPairs(input.query || {});
  return { headers: headers.names, query: query.names,
    text: [input.method.toLowerCase(), input.rawPath, query.text, headers.text, ''].join('\n') };
}

/**
 * Sign a COS request, deliberately using the first HMAC's hexadecimal TEXT as the second key.
 * @param {{method: string, rawPath: string, headers: Record<string,string>, query?: Record<string,string>, keyTime: string, accessKey: string, secretKey: string}} input Request and credential material.
 * @returns {{authorization: string, canonical: string, stringToSign: string, signature: string}} Sensitive task-scoped signature values.
 */
export function signRequest(input) {
  const canonical = canonicalRequest(input);
  const stringToSign = ['sha1', input.keyTime, digest('sha1', canonical.text), ''].join('\n');
  const key = hmac({ algorithm: 'sha1', key: input.secretKey, message: input.keyTime });
  const signature = hmac({ algorithm: 'sha1', key, message: stringToSign, keyEncoding: 'utf8' });
  return {
    authorization: `q-sign-algorithm=sha1&q-ak=${input.accessKey}&q-sign-time=${input.keyTime}&q-key-time=${input.keyTime}&q-header-list=${canonical.headers}&q-url-param-list=${canonical.query}&q-signature=${signature}`,
    canonical: canonical.text, stringToSign, signature,
  };
}
