import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { sign, verify } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { build } from 'esbuild';
import { validateRuntimeRequirements } from '../scripts/runtime-requirements.mjs';
import { bundlePlugin } from '../scripts/build.mjs';

// Public RFC6979/test keys only. Node/OpenSSL is independent of native CryptoKit.
const fixture = JSON.parse(await readFile(new URL('fixtures/ecdsa-p256-vectors.json', import.meta.url), 'utf8'));
let calls = 0;
const formats = [];
const bridge = {
  base64: value => Buffer.from(value).toString('base64'),
  ecdsaP256Sign: ({ privateKeyPEM, message, signatureFormat, encoding }) => {
    calls++; formats.push(signatureFormat);
    return sign('sha256', Buffer.from(message), { key: privateKeyPEM,
      dsaEncoding: signatureFormat === 'der' ? 'der' : 'ieee-p1363' }).toString(encoding);
  },
  ecdsaP256Verify: ({ publicKeyPEM, message, signature, signatureFormat, encoding }) => {
    calls++; formats.push(signatureFormat);
    return verify('sha256', Buffer.from(message), { key: publicKeyPEM,
      dsaEncoding: signatureFormat === 'der' ? 'der' : 'ieee-p1363' }, Buffer.from(signature, encoding));
  },
};
const built = await build({ entryPoints: [fileURLToPath(new URL('../src/index.mjs', import.meta.url))],
  bundle: true, write: false, platform: 'neutral', format: 'iife', globalName: 'sdk', target: 'es2020' });
const realm = vm.createContext({ uPic: { crypto: bridge } });
vm.runInContext(built.outputFiles[0].text, realm, { timeout: 1000 });
const sdk = realm.sdk;

test('P256 fixed RFC6979/OpenSSL signatures verify in either format independently of outer encoding', () => {
  for (const vector of fixture.vectors) {
    for (const [signatureFormat, hex] of [['der', vector.derHex], ['p1363', vector.p1363Hex]]) {
      for (const encoding of ['hex', 'base64', 'base64url']) {
        const options = { publicKeyPEM: vector.publicKey, message: vector.message, signatureFormat,
          signature: Buffer.from(hex, 'hex').toString(encoding), encoding };
        assert.equal(sdk.ecdsaP256Verify(options), true);
        assert.equal(formats.at(-1), signatureFormat);
        assert.equal(sdk.ecdsaP256Verify({ ...options, message: vector.message + '!' }), false);
        assert.equal(sdk.ecdsaP256Verify({ ...options, publicKeyPEM: fixture.otherPublicKey }), false);
      }
    }
  }
});

test('P256 wrapper signs both SEC1/PKCS8 without guessing signature format from Base64URL', () => {
  for (const vector of fixture.vectors) {
    for (const privateKeyPEM of [vector.sec1, vector.pkcs8]) {
      for (const signatureFormat of ['der', 'p1363']) {
        for (const encoding of ['hex', 'base64', 'base64url']) {
          const signature = sdk.ecdsaP256Sign({ privateKeyPEM, message: vector.message, signatureFormat, encoding });
          assert.equal(formats.at(-1), signatureFormat);
          const bytes = Buffer.from(signature, encoding);
          if (signatureFormat === 'p1363') assert.equal(bytes.length, 64);
          else { assert.equal(bytes[0], 0x30); assert.ok(bytes.length >= 8 && bytes.length <= 72); }
          assert.equal(sdk.ecdsaP256Verify({ publicKeyPEM: vector.publicKey, message: vector.message,
            signature, signatureFormat, encoding }), true);
        }
      }
    }
  }
  const signature = sdk.ecdsaP256Sign({ privateKeyPEM: fixture.vectors[0].sec1, message: '', signatureFormat: 'p1363' });
  assert.equal(Buffer.from(signature, 'base64').length, 64);
  assert.ok(signature.endsWith('=='));
});

test('P256 wrapper rejects bad options Unicode and byte limits before any signing call without echoing secrets', () => {
  const base = { privateKeyPEM: fixture.vectors[0].pkcs8, message: 'metadata', signatureFormat: 'der' };
  const before = calls;
  for (const options of [null, [], { ...base, signatureFormat: undefined }, { ...base, signatureFormat: 'raw' },
    { ...base, privateKeyPEM: null }, { ...base, privateKeyPEM: '' }, { ...base, privateKeyPEM: '雪' },
    { ...base, privateKeyPEM: 'k'.repeat(16385) }, { ...base, message: '\ud800' },
    { ...base, message: 'a'.repeat(32769) }, { ...base, message: '😀'.repeat(8193) },
    { ...base, encoding: null }, { ...base, encoding: 'utf8' }, { ...base, algorithm: 'sha384' },
    { ...base, password: 'SECRET-private-key-marker' }]) {
    assert.throws(() => sdk.ecdsaP256Sign(options), error => !error.message.includes('SECRET-private-key-marker'));
  }
  assert.equal(calls, before);
  for (const message of ['a'.repeat(32768), '😀'.repeat(8192)]) {
    const signature = sdk.ecdsaP256Sign({ ...base, message, signatureFormat: 'p1363' });
    assert.equal(Buffer.from(signature, 'base64').length, 64);
  }
});

test('P256 verification requires an explicit canonical encoding and correctly sized signature before native calls', () => {
  const vector = fixture.vectors[0];
  const base = { publicKeyPEM: vector.publicKey, message: vector.message, signature: vector.p1363Hex,
    signatureFormat: 'p1363', encoding: 'hex' };
  const before = calls;
  for (const patch of [{ encoding: undefined }, { encoding: null }, { encoding: 'utf8' },
    { signatureFormat: undefined }, { signatureFormat: 'raw' }, { signature: '00'.repeat(63) },
    { signature: '00'.repeat(65) }, { signature: '+1' + vector.p1363Hex.slice(2) },
    { signature: 'AA==\n', encoding: 'base64' }, { signature: 'AB==', encoding: 'base64' },
    { signature: '-_+=', encoding: 'base64url' }, { signature: '00'.repeat(73), signatureFormat: 'der' },
    { signature: '00'.repeat(7), signatureFormat: 'der' }, { publicKeyPEM: '' }, { message: null },
    { password: 'SECRET-private-key-marker' }]) {
    assert.throws(() => sdk.ecdsaP256Verify({ ...base, ...patch }), error => !error.message.includes('SECRET-private-key-marker'));
  }
  assert.equal(calls, before);
});

test('P256 capability only promises the implemented fixed curve/hash under protocol 2', () => {
  const requiredCapabilities = ['crypto.ecdsa.p256.sha256'];
  assert.doesNotThrow(() => validateRuntimeRequirements({ sdkVersion: 2, requiredCapabilities }));
  assert.throws(() => validateRuntimeRequirements({ sdkVersion: 1, requiredCapabilities }));
  for (const name of ['crypto.ecdsa', 'crypto.ecdsa.p384.sha384', 'crypto.ecdsa.p256.sha512', 'crypto.es256']) {
    assert.throws(() => validateRuntimeRequirements({ sdkVersion: 2, requiredCapabilities: [name] }));
  }
});

test('P256 example bundles only its own primitives and authenticates the synthetic response with a configured public key', async () => {
  const { code, manifest } = await bundlePlugin(fileURLToPath(new URL('../examples/ecdsa-metadata', import.meta.url)));
  assert.deepEqual(manifest.requiredCapabilities, ['crypto.ecdsa.p256.sha256', 'config.multiline']);
  for (const unrelated of ['rsaSign', 'hkdfSHA256', 'aesGCMSeal', 'signS3', 'signOSS']) assert.equal(code.includes(unrelated), false);
  const example = vm.createContext({ uPic: { crypto: bridge } });
  vm.runInContext(code, example, { timeout: 1000 });
  const vector = fixture.vectors[0];
  const ctx = { config: { endpoint: 'https://upload.example.invalid/file', responseKey: vector.publicKey },
    secrets: { privateKey: vector.pkcs8 }, objectKey: 'images/示例.png', nowSeconds: 1, timestamp: '1970-01-01T00:00:01Z',
    file: { name: '示例.png', size: 0, mimeType: 'image/png', sha256: 'a'.repeat(64), md5: 'b'.repeat(32) } };
  const prepared = example.prepareUpload(ctx);
  assert.equal(verify('sha256', Buffer.from(ctx.objectKey), { key: vector.publicKey, dsaEncoding: 'ieee-p1363' },
    Buffer.from(prepared.headers['X-Example-Signature'], 'base64url')), true);
  const url = 'https://cdn.example.invalid/file.png';
  const signature = sign('sha256', Buffer.from(url), { key: vector.pkcs8, dsaEncoding: 'der' }).toString('base64');
  const finish = { ...ctx, prepared, response: { status: 201, headers: {}, body: JSON.stringify({ url, signature }) } };
  assert.equal(example.finishUpload(finish).url, url);
  assert.throws(() => example.finishUpload({ ...finish, config: { ...ctx.config, responseKey: fixture.otherPublicKey } }), /Response signature is invalid/);
  assert.throws(() => example.finishUpload({ ...finish, response: { ...finish.response, body: JSON.stringify({ url: url + '?changed', signature }) } }), /Response signature is invalid/);
});
