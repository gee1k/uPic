import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { pbkdf2Sync, hkdfSync, createHmac, createDecipheriv } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { build } from 'esbuild';
import { bundlePlugin } from '../scripts/build.mjs';
import { validateRuntimeRequirements } from '../scripts/runtime-requirements.mjs';

const { vectors, chain } = JSON.parse(await readFile(new URL('fixtures/pbkdf2-vectors.json', import.meta.url), 'utf8'));
const bytes = input => Buffer.from(input.value, input.encoding === 'utf8' ? 'utf8' : input.encoding);
let calls = 0;
const bridge = {
  base64: value => Buffer.from(value).toString('base64'),
  pbkdf2SHA256: ({ password, salt, iterations, length, encoding }) => {
    calls++;
    return pbkdf2Sync(bytes(password), bytes(salt), iterations, length, 'sha256').toString(encoding);
  },
  hkdfSHA256: ({ inputKeyMaterial, salt, info, length, encoding }) =>
    Buffer.from(hkdfSync('sha256', bytes(inputKeyMaterial), bytes(salt), bytes(info), length)).toString(encoding),
  hmacBytes: ({ algorithm, key, message, encoding }) => createHmac(algorithm, bytes(key)).update(bytes(message)).digest(encoding),
  aesGCMOpen: ({ key, box, aad, encoding }) => {
    const cipher = createDecipheriv('aes-256-gcm', bytes(key), Buffer.from(box.nonce, box.encoding));
    cipher.setAuthTag(Buffer.from(box.tag, box.encoding)); cipher.setAAD(bytes(aad));
    return Buffer.concat([cipher.update(Buffer.from(box.ciphertext, box.encoding)), cipher.final()]).toString(encoding);
  },
};
const built = await build({ entryPoints: [fileURLToPath(new URL('../src/index.mjs', import.meta.url))],
  bundle: true, write: false, platform: 'neutral', format: 'iife', globalName: 'sdk', target: 'es2020' });
const realm = vm.createContext({ uPic: { crypto: bridge } });
vm.runInContext(built.outputFiles[0].text, realm, { timeout: 1000 });
const sdk = realm.sdk;
const options = vector => ({ password: { value: vector.passwordHex.repeat(vector.passwordRepeat ?? 1), encoding: 'hex' },
  salt: { value: vector.saltHex.repeat(vector.saltRepeat ?? 1), encoding: 'hex' }, iterations: vector.iterations, length: vector.length });

test('PBKDF2 matches published RFC7914 and independent fixtures including one/two-block cost boundaries', () => {
  for (const vector of vectors) {
    assert.equal(sdk.pbkdf2SHA256(options(vector)), vector.derivedHex, vector.name);
    if (vector.iterations < 100000) {
      for (const encoding of ['base64', 'base64url']) {
        assert.equal(sdk.pbkdf2SHA256({ ...options(vector), encoding }), Buffer.from(vector.derivedHex, 'hex').toString(encoding));
      }
    }
  }
  const empty = vectors.find(v => v.name === 'empty-password-and-salt');
  const defaults = options(empty); delete defaults.length;
  assert.equal(sdk.pbkdf2SHA256(defaults), empty.derivedHex);
});

test('PBKDF2 uses exact bytes across encodings and preserves Unicode normalization differences', () => {
  for (const vector of vectors.filter(v => ['unicode-nul', 'binary-all-octets'].includes(v.name))) {
    for (const encoding of ['hex', 'base64', 'base64url', ...(vector.name === 'unicode-nul' ? ['utf8'] : [])]) {
      assert.equal(sdk.pbkdf2SHA256({ ...options(vector),
        password: { value: Buffer.from(vector.passwordHex, 'hex').toString(encoding), encoding },
        salt: { value: Buffer.from(vector.saltHex, 'hex').toString(encoding), encoding } }), vector.derivedHex);
    }
  }
  const nfc = vectors.find(v => v.name === 'nfc-not-normalized'), nfd = vectors.find(v => v.name === 'nfd-not-normalized');
  assert.notEqual(sdk.pbkdf2SHA256(options(nfc)), sdk.pbkdf2SHA256(options(nfd)));
});

test('PBKDF2 rejects explicit cost overflows, malformed parameters and oversize input before the host call', () => {
  const base = options(vectors[0]);
  const before = calls;
  for (const patch of [{ iterations: undefined }, { iterations: 0 }, { iterations: -1 }, { iterations: 1.5 },
    { iterations: 1000001, length: 1 }, { iterations: Number.MAX_SAFE_INTEGER }, { iterations: Infinity },
    { iterations: true }, { iterations: '1000' }, { iterations: null }, { length: null }, { length: 0 },
    { length: 65 }, { length: 32.5 }, { length: true }, { length: NaN }, { iterations: 500001, length: 33 },
    { iterations: 600000, length: 64 }, { encoding: null }, { encoding: 'utf8' }, { salt: undefined },
    { salt: null }, { password: null }, { password: { value: '\ud800', encoding: 'utf8' } },
    { algorithm: 'sha1' }, { calibrate: true }, { password: { value: 'SECRET-password-marker', encoding: 'utf8', typo: true } }]) {
    assert.throws(() => sdk.pbkdf2SHA256({ ...base, ...patch }), error => !error.message.includes('SECRET-password-marker'));
  }
  for (const key of ['password', 'salt']) {
    for (const input of [{ value: 'a'.repeat(32769), encoding: 'utf8' },
      { value: '😀'.repeat(8193), encoding: 'utf8' }, { value: '00'.repeat(32769), encoding: 'hex' },
      { value: '+1', encoding: 'hex' }, { value: '-0', encoding: 'hex' },
      { value: 'Zh==', encoding: 'base64' }, { value: 'Zg', encoding: 'base64' },
      { value: 'Zg==\n', encoding: 'base64' }, { value: '/w==', encoding: 'base64url' }]) {
      assert.throws(() => sdk.pbkdf2SHA256({ ...base, [key]: input }));
    }
  }
  assert.equal(calls, before);
});

test('PBKDF2 requires its exact protocol2 capability and never promises SHA1, calibration or arbitrary KDFs', () => {
  const requiredCapabilities = ['crypto.pbkdf2.sha256'];
  assert.doesNotThrow(() => validateRuntimeRequirements({ sdkVersion: 2, requiredCapabilities }));
  assert.throws(() => validateRuntimeRequirements({ sdkVersion: 1, requiredCapabilities }));
  for (const name of ['crypto.pbkdf2', 'crypto.pbkdf2.sha1', 'crypto.pbkdf2.sha512', 'crypto.scrypt']) {
    assert.throws(() => validateRuntimeRequirements({ sdkVersion: 2, requiredCapabilities: [name] }));
  }
});

test('password metadata example derives distinct subkeys without persisting them and authenticates before JSON parsing', async () => {
  const { code, manifest } = await bundlePlugin(fileURLToPath(new URL('../examples/password-metadata', import.meta.url)));
  assert.ok(manifest.requiredCapabilities.includes('crypto.pbkdf2.sha256'));
  for (const unrelated of ['rsaSign', 'ecdsaP256Sign', 'chachaPolySeal', 'signS3']) assert.equal(code.includes(unrelated), false);
  const example = vm.createContext({ uPic: { crypto: bridge } });
  vm.runInContext(code, example, { timeout: 1000 });
  const ctx = { config: { endpoint: 'https://upload.example.invalid/file', salt: chain.saltHex, iterations: String(chain.iterations) },
    secrets: { password: chain.password }, objectKey: chain.objectKey, nowSeconds: 1, timestamp: '1970-01-01T00:00:01Z',
    file: { name: 'file.png', size: 0, mimeType: 'image/png', sha256: 'a'.repeat(64), md5: 'b'.repeat(32) } };
  const prepared = example.prepareUpload(ctx);
  assert.equal(prepared.headers['X-Example-MAC'], chain.requestHMACBase64);
  for (const sensitive of [chain.password, chain.keyHex, chain.requestKeyHex, chain.responseKeyHex]) {
    assert.equal(JSON.stringify(prepared).includes(sensitive), false);
  }
  const finish = { ...ctx, prepared, response: { status: 201, headers: {}, body: JSON.stringify(chain.box) } };
  assert.equal(example.finishUpload(finish).url, chain.url);
  assert.throws(() => example.finishUpload({ ...finish, secrets: { password: chain.password + '!' } }));
  assert.throws(() => example.prepareUpload({ ...ctx, config: { ...ctx.config, iterations: '600000.0' } }), /Invalid protocol iteration count/);
});
