import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { createHash, createHmac } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { build } from 'esbuild';

const bridge = {
  digest: (algorithm, value, encoding = 'hex') => createHash(algorithm).update(value, 'utf8').digest(encoding),
  hmac: (algorithm, key, message, encoding = 'hex', keyEncoding = 'utf8') => createHmac(algorithm, Buffer.from(key, keyEncoding)).update(message, 'utf8').digest(encoding),
  base64: value => Buffer.from(value, 'utf8').toString('base64'),
};
const built = await build({ entryPoints: [fileURLToPath(new URL('../src/index.mjs', import.meta.url))],
  bundle: true, write: false, platform: 'neutral', format: 'iife', globalName: 'sdk', target: 'es2020' });
const realm = vm.createContext({ uPic: { crypto: bridge } });
vm.runInContext(built.outputFiles[0].text, realm, { timeout: 1000 });
const sdk = realm.sdk;
const response = (body = '{}', status = 200, headers = {}) => ({ body, status, headers });

test('byte conversions match RFC 4648 Base16/Base64 vectors and explicit Base64URL padding', () => {
  // RFC 4648 section 10. Expected strings are independent of the implementation.
  const vectors = [['', ''], ['66', 'Zg=='], ['666f', 'Zm8='], ['666f6f', 'Zm9v'],
    ['666f6f62', 'Zm9vYg=='], ['666f6f6261', 'Zm9vYmE='], ['666f6f626172', 'Zm9vYmFy']];
  for (const [hex, base64] of vectors) {
    assert.equal(sdk.convertBytes(hex, { from: 'hex', to: 'base64' }), base64);
    assert.equal(sdk.convertBytes(base64, { from: 'base64', to: 'hex' }), hex);
    assert.equal(sdk.convertBytes(base64.replace(/=+$/, ''), { from: 'base64url', to: 'hex' }), hex);
    assert.equal(sdk.convertBytes(hex, { from: 'hex', to: 'base64url', padding: true }), base64);
    assert.equal(sdk.convertBytes(hex, { from: 'hex', to: 'base64url' }), base64.replace(/=+$/, ''));
  }
  assert.equal(sdk.convertBytes('fbffff', { from: 'hex', to: 'base64' }), '+///');
  assert.equal(sdk.convertBytes('fbffff', { from: 'hex', to: 'base64url' }), '-___');
  assert.equal(sdk.convertBytes('-___', { from: 'base64url', to: 'hex' }), 'fbffff');
});

test('byte conversions preserve every byte value and octet boundaries against Node Buffer', () => {
  for (const length of [0, 1, 2, 3, 4, 63, 64, 65, 127, 128, 129, 256, 1025]) {
    const bytes = Buffer.from(Array.from({ length }, (_, index) => index % 256));
    const hex = bytes.toString('hex');
    assert.equal(sdk.convertBytes(hex.toUpperCase(), { from: 'hex', to: 'base64' }), bytes.toString('base64'));
    assert.equal(sdk.convertBytes(hex, { from: 'hex', to: 'base64url' }), bytes.toString('base64url'));
    assert.equal(sdk.convertBytes(bytes.toString('base64'), { from: 'base64', to: 'hex' }), hex);
    assert.equal(sdk.convertBytes(bytes.toString('base64url'), { from: 'base64url', to: 'hex' }), hex);
  }
});

test('byte decoding rejects malformed alphabet, padding and noncanonical unused bits', () => {
  for (const value of ['f', 'fg', '00 ', '-1', '0x00']) assert.throws(() => sdk.convertBytes(value, { from: 'hex', to: 'base64' }));
  for (const value of ['Z', 'Zg', 'Zg=', 'Zg===', '=Zg=', 'Zg==\n', 'Z g==', '-w==', '_w==', 'Zh==', 'Zm9=', 'AAAA=', '====']) {
    assert.throws(() => sdk.convertBytes(value, { from: 'base64', to: 'hex' }), /Base64/);
  }
  for (const value of ['Z', 'Zg=', 'Zh', 'Zm9', '+w==', '/w==', 'Zg== ', 'AAAA=']) {
    assert.throws(() => sdk.convertBytes(value, { from: 'base64url', to: 'hex' }), /Base64/);
  }
  for (const options of [{ from: 'ascii', to: 'hex' }, { from: 'hex', to: 'utf8' }, { from: 'hex', to: 'hex', padding: false }]) {
    assert.throws(() => sdk.convertBytes('', options));
  }
  assert.throws(() => sdk.convertBytes(null, { from: 'hex', to: 'base64' }));
});

test('existing byte helpers retain padded outputs and reject ambiguous Base64 input', () => {
  assert.equal(sdk.hexBase64('900150983CD24FB0D6963F7D28E17F72'), 'kAFQmDzST7DWlj99KOF/cg==');
  assert.equal(sdk.urlBase64('/w=='), '_w==');
  assert.equal(sdk.urlBase64(''), '');
  for (const value of ['Zh==', '/x==', 'not base64', '/w']) assert.throws(() => sdk.urlBase64(value));
});

test('query encoding retains order, duplicate names, empty fields and literal plus/percent bytes', () => {
  const entries = [['tag', 'second'], ['tag', 'first'], ['', ''], ['space key', '照片 +%/?!'], ['empty', '']];
  assert.equal(sdk.queryString(entries), 'tag=second&tag=first&=&space%20key=%E7%85%A7%E7%89%87%20%2B%25%2F%3F%21&empty=');
  assert.equal(sdk.queryString([['encoded', '%2F']]), 'encoded=%252F');
  assert.equal(sdk.queryString([]), '');
  assert.deepEqual(entries[0], ['tag', 'second'], 'input order and values are not mutated');
  for (const value of [null, {}, [['only-one']], [['x', undefined]], [['x', 1]], [['x', 'line\nsecret']], [['x', '\ud800']],
    new Array(1), [new Array(2)], [[, 'value']], [['key', ,]]]) {
    assert.throws(() => sdk.queryString(value));
  }
});

test('HTTP checks distinguish transport success from protocol success and support exact status sets', () => {
  for (const status of [200, 201, 204, 206, 299]) assert.doesNotThrow(() => sdk.expectStatus(response('', status)));
  for (const status of [199, 300, 403, 500]) assert.throws(() => sdk.expectStatus(response('secret', status)), new RegExp(`HTTP ${status}`));
  assert.doesNotThrow(() => sdk.expectStatus(response('', 201), { statuses: [201] }));
  assert.throws(() => sdk.expectStatus(response('', 200), { statuses: [201] }), /HTTP 200/);
  for (const status of [NaN, Infinity, 200.5, 99, 600, '200']) assert.throws(() => sdk.expectStatus(response('', status)), /invalid HTTP/);
  for (const statuses of [[], [200, 600], [200.5], ['200'], null, [200, ,]]) assert.throws(() => sdk.expectStatus(response(), { statuses }));
  assert.equal(sdk.jsonResponse(response('{"success":false}')).success, false, 'provider success must be checked by the plugin');
});

test('JSON response checks redact parser excerpts and preserve unknown fields for plugin validation', () => {
  for (const body of ['SECRET FROM SERVER', '{"SECRET":', 'null', '[]', 'true', '123', '"SECRET"', '']) {
    assert.throws(() => sdk.jsonResponse(response(body), { label: 'Example' }), error => !error.message.includes('SECRET'));
  }
  assert.throws(() => sdk.jsonResponse(response('SECRET', 403)), error => error.message.includes('HTTP 403') && !error.message.includes('SECRET'));
  const parsed = sdk.jsonResponse(response('{"data":{"url":"https://example.invalid/file"},"__proto__":{"polluted":true}}'));
  assert.equal(sdk.jsonObject(parsed.data).url, 'https://example.invalid/file');
  assert.equal(Object.hasOwn(parsed, '__proto__'), true);
  assert.equal({}.polluted, undefined);
  for (const value of [null, undefined, [], true, 1, 'text']) assert.throws(() => sdk.jsonObject(value));
});

test('response header lookup is case-insensitive, preserves bytes and rejects ambiguous fields', () => {
  assert.equal(sdk.responseHeader(response('', 200, { ETag: ' W/"raw,opaque" ' }), 'etag'), ' W/"raw,opaque" ');
  assert.equal(sdk.responseHeader(response('', 200, { Location: '' }), 'location'), '');
  assert.equal(sdk.responseHeader(response(), 'Location'), undefined);
  assert.equal(sdk.responseHeader(response('', 200, Object.create({ Location: 'inherited' })), 'Location'), undefined);
  for (const headers of [{ ETag: 'same', etag: 'same' }, { ETag: 'one', etag: 'two' }, { ETag: 'secret\r\nInjected: yes' }]) {
    assert.throws(() => sdk.responseHeader(response('', 200, headers), 'etag'), error => !error.message.includes('secret'));
  }
  for (const name of ['', 'ETag:', 'bad name', 'x\nname', undefined]) assert.throws(() => sdk.responseHeader(response(), name));
});

test('SHA-384/512 helper outputs match independent Python fixtures including RFC 4231 and block boundaries', async () => {
  const vectors = JSON.parse(await readFile(new URL('fixtures/crypto-vectors.json', import.meta.url), 'utf8'));
  for (const vector of vectors) {
    assert.equal(sdk.digest(vector.algorithm, vector.message), vector.digestHex, vector.name);
    assert.equal(sdk.digest(vector.algorithm, vector.message, 'base64'), vector.digestBase64, vector.name);
    assert.equal(sdk.hmac({ algorithm: vector.algorithm, key: vector.key, keyEncoding: vector.keyEncoding, message: vector.message }), vector.hmacHex, vector.name);
    assert.equal(sdk.hmac({ algorithm: vector.algorithm, key: vector.key, keyEncoding: vector.keyEncoding, message: vector.message, encoding: 'base64' }), vector.hmacBase64, vector.name);
  }
});
