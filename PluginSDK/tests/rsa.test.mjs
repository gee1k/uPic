import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { constants, createPrivateKey, sign, verify } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { build } from 'esbuild';
import { validateRuntimeRequirements } from '../scripts/runtime-requirements.mjs';

// These keys are deliberately public, newly generated test material, not credentials.
const vectors = JSON.parse(await readFile(new URL('fixtures/rsa-vectors.json', import.meta.url), 'utf8'));
let calls = 0;
const bridge = {
  base64: value => Buffer.from(value).toString('base64'),
  rsaSign: ({ privateKeyPEM, message, encoding }) => {
    calls++;
    const key = createPrivateKey(privateKeyPEM);
    assert.equal(key.asymmetricKeyType, 'rsa');
    return sign('sha256', Buffer.from(message), { key, padding: constants.RSA_PKCS1_PADDING }).toString(encoding);
  },
};
const built = await build({ entryPoints: [fileURLToPath(new URL('../src/index.mjs', import.meta.url))],
  bundle: true, write: false, platform: 'neutral', format: 'iife', globalName: 'sdk', target: 'es2020' });
const realm = vm.createContext({ uPic: { crypto: bridge } });
vm.runInContext(built.outputFiles[0].text, realm, { timeout: 1000 });
const sdk = realm.sdk;

test('RSA wrapper matches immutable OpenSSL PKCS1v1.5 SHA256 answers in both private key containers', () => {
  for (const vector of vectors.filter(v => v.bits >= 2048)) {
    for (const privateKeyPEM of [vector.pkcs1, vector.pkcs8]) {
      const options = { privateKeyPEM, message: vector.message };
      assert.equal(sdk.rsaSign(options), vector.signatureBase64);
      assert.equal(sdk.rsaSign({ ...options, encoding: 'hex' }), vector.signatureHex);
      const url = sdk.rsaSign({ ...options, encoding: 'base64url' });
      assert.equal(url, Buffer.from(vector.signatureHex, 'hex').toString('base64url'));
      assert.equal(verify('sha256', Buffer.from(vector.message), { key: vector.publicKey, padding: constants.RSA_PKCS1_PADDING }, Buffer.from(url, 'base64url')), true);
      assert.equal(verify('sha256', Buffer.from('changed'), vector.publicKey, Buffer.from(url, 'base64url')), false);
    }
  }
});

test('RSA wrapper validates metadata sizes, UTF8, fixed algorithm and unknown options before signing', () => {
  const base = { privateKeyPEM: vectors[1].pkcs8, message: 'metadata' };
  const before = calls;
  for (const options of [null, [], { ...base, privateKeyPEM: null }, { ...base, privateKeyPEM: '' },
    { ...base, privateKeyPEM: 'k'.repeat(16385) }, { ...base, privateKeyPEM: '非ASCII' },
    { ...base, message: null }, { ...base, message: 'a'.repeat(32769) }, { ...base, message: '😀'.repeat(8193) },
    { ...base, message: '\ud800' }, { ...base, encoding: 'utf8' }, { ...base, encoding: null },
    { ...base, algorithm: 'rsa-pss' }, { ...base, password: 'SECRET' }]) {
    assert.throws(() => sdk.rsaSign(options), error => !error.message.includes('SECRET'));
  }
  assert.equal(calls, before);
  assert.equal(Buffer.from(sdk.rsaSign({ ...base, message: '' }), 'base64').length, 256);
  assert.equal(Buffer.from(sdk.rsaSign({ ...base, message: 'a'.repeat(32768) }), 'base64').length, 256);
});

test('RSA capability is precise and cannot accidentally promise PSS, ECDSA or token protocols', () => {
  const requiredCapabilities = ['crypto.rsa.pkcs1v15.sha256'];
  assert.doesNotThrow(() => validateRuntimeRequirements({ sdkVersion: 2, requiredCapabilities }));
  assert.throws(() => validateRuntimeRequirements({ sdkVersion: 1, requiredCapabilities }));
  for (const name of ['crypto.rsa', 'crypto.rsa.pss.sha256', 'crypto.ecdsa', 'crypto.jwt']) {
    assert.throws(() => validateRuntimeRequirements({ sdkVersion: 2, requiredCapabilities: [name] }));
  }
});

test('documented multiline-secret example bundles and signs without weakening HTTP secret validation', async () => {
  const { bundlePlugin } = await import('../scripts/build.mjs');
  const { code } = await bundlePlugin(fileURLToPath(new URL('../examples/rsa-metadata', import.meta.url)));
  const example = vm.createContext({ uPic: { crypto: bridge } });
  vm.runInContext(code, example, { timeout: 1000 });
  for (const vector of vectors.filter(v => v.bits >= 2048)) {
    for (const privateKey of [vector.pkcs1, vector.pkcs8.replaceAll('\n', '\r\n')]) {
      const ctx = { config: { endpoint: 'https://upload.example.invalid/file' }, secrets: { privateKey },
        objectKey: 'images/示例.png', nowSeconds: 1, timestamp: '1970-01-01T00:00:01Z',
        file: { name: '示例.png', mimeType: 'image/png', size: 0, sha256: 'a'.repeat(64), md5: 'b'.repeat(32) } };
      assert.throws(() => sdk.secret(ctx, 'privateKey'), /control characters/);
      const prepared = example.prepareUpload(ctx);
      assert.equal(verify('sha256', Buffer.from(ctx.objectKey), vector.publicKey,
        Buffer.from(prepared.headers['X-Example-Signature'], 'base64')), true);
      assert.equal(example.finishUpload({ ...ctx, prepared, response: { status: 201, headers: {}, body: '{"url":"https://cdn.example.invalid/file"}' } }).url,
        'https://cdn.example.invalid/file');
      assert.throws(() => example.prepareUpload({ ...ctx, secrets: {} }), /Private key is required/);
    }
  }
});
