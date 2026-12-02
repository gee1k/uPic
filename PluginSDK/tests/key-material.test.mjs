import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { hkdfSync } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { build } from 'esbuild';
import { validateRuntimeRequirements } from '../scripts/runtime-requirements.mjs';

const vectors = JSON.parse(await readFile(new URL('fixtures/hkdf-vectors.json', import.meta.url), 'utf8'));
let calls = 0;
let failRandom = false;
const crypto = {
  base64: value => Buffer.from(value, 'utf8').toString('base64'),
  randomBytes: ({ length, encoding }) => {
    calls++;
    if (failRandom) throw new Error('Entropy unavailable');
    return Buffer.from(Array.from({ length }, (_, i) => i % 256)).toString(encoding);
  },
  hkdfSHA256: ({ inputKeyMaterial, salt, info, length, encoding }) => {
    calls++;
    for (const input of [inputKeyMaterial, salt, info]) assert.equal(input.encoding, 'base64');
    return Buffer.from(hkdfSync('sha256', Buffer.from(inputKeyMaterial.value, 'base64'),
      Buffer.from(salt.value, 'base64'), Buffer.from(info.value, 'base64'), length)).toString(encoding);
  },
};
const built = await build({ entryPoints: [fileURLToPath(new URL('../src/index.mjs', import.meta.url))],
  bundle: true, write: false, platform: 'neutral', format: 'iife', globalName: 'sdk', target: 'es2020' });
const realm = vm.createContext({ uPic: { crypto } });
vm.runInContext(built.outputFiles[0].text, realm, { timeout: 1000 });
const sdk = realm.sdk;
const input = (value, encoding = 'hex') => ({ value, encoding });

test('HKDF helpers match RFC 5869 cases 1–3 through an independent Node implementation', () => {
  for (const vector of vectors) {
    const options = { inputKeyMaterial: input(vector.ikm), salt: input(vector.salt), info: input(vector.info), length: vector.length };
    assert.equal(sdk.hkdfSHA256(options), vector.okm);
    for (const encoding of ['base64', 'base64url']) {
      assert.equal(sdk.hkdfSHA256({ ...options, encoding }), Buffer.from(vector.okm, 'hex').toString(encoding));
    }
  }
  assert.equal(sdk.hkdfSHA256({ inputKeyMaterial: input(vectors[2].ikm), length: 42 }), vectors[2].okm);
});

test('HKDF uses explicit binary/UTF-8 encodings and preserves NUL and supplementary Unicode', () => {
  const key = '照片\0😀';
  const base = { inputKeyMaterial: input(key, 'utf8'), salt: input('_w', 'base64url'), info: input('AP8=', 'base64') };
  const expected = Buffer.from(hkdfSync('sha256', Buffer.from(key), Buffer.from([255]), Buffer.from([0,255]), 32)).toString('hex');
  assert.equal(sdk.hkdfSHA256(base), expected);
  assert.equal(sdk.hkdfSHA256({ ...base, inputKeyMaterial: input(Buffer.from(key).toString('hex')) }), expected);
  assert.equal(sdk.hkdfSHA256({ inputKeyMaterial: input('00'), length: 8160 }).length, 16320);
  assert.equal(sdk.hkdfSHA256({ inputKeyMaterial: input('a'.repeat(32768), 'utf8') }).length, 64);
});

test('invalid key material is rejected before the HKDF host call without echoing secret values', () => {
  const before = calls;
  const base = { inputKeyMaterial: input('00') };
  for (const length of [0, -1, 8161, 1.5, NaN, Infinity, '32', null]) assert.throws(() => sdk.hkdfSHA256({ ...base, length }));
  for (const value of [input('SECRET!', 'hex'), input('Zh==', 'base64'), input('Zh', 'base64url'), input('\ud800', 'utf8'),
    input('ab'.repeat(32769)), input('😀'.repeat(8193), 'utf8'), input('00', 'guess'), null, {}, { value: '00' }]) {
    assert.throws(() => sdk.hkdfSHA256({ inputKeyMaterial: value }), error => !error.message.includes('SECRET'));
  }
  for (const options of [null, [], { ...base, salt: null }, { ...base, info: { ...input('00'), typo: 1 } },
    { ...base, typo: 1 }, { ...base, encoding: null }, { ...base, encoding: 'utf8' }]) assert.throws(() => sdk.hkdfSHA256(options));
  assert.equal(calls, before);
});

test('random byte helper supplies safe defaults, encodings, bounds and propagates source failure', () => {
  assert.equal(sdk.randomBytes(), '000102030405060708090a0b0c0d0e0f');
  for (const encoding of ['hex', 'base64', 'base64url']) {
    assert.equal(sdk.randomBytes({ length: 256, encoding }), Buffer.from(Array.from({ length: 256 }, (_, i) => i)).toString(encoding));
  }
  assert.equal(sdk.randomBytes({ length: 1024 }).length, 2048);
  const before = calls;
  for (const length of [0, -1, 1025, 1.5, NaN, Infinity, '16', null]) assert.throws(() => sdk.randomBytes({ length }));
  for (const options of [null, [], { encoding: 'utf8' }, { encoding: null }, { seed: 'unsafe' }]) assert.throws(() => sdk.randomBytes(options));
  assert.equal(calls, before);
  failRandom = true;
  try { assert.throws(() => sdk.randomBytes(), /Entropy unavailable/); } finally { failRandom = false; }
});

test('random and HKDF requirements need protocol 2 and reject unimplemented variants', () => {
  for (const capability of ['crypto.randombytes', 'crypto.hkdf.sha256']) {
    assert.doesNotThrow(() => validateRuntimeRequirements({ sdkVersion: 2, requiredCapabilities: [capability] }));
    assert.throws(() => validateRuntimeRequirements({ sdkVersion: 1, requiredCapabilities: [capability] }));
  }
  for (const capability of ['crypto.hkdf.sha512', 'crypto.aes.cbc', 'crypto.random']) {
    assert.throws(() => validateRuntimeRequirements({ sdkVersion: 2, requiredCapabilities: [capability] }));
  }
});
