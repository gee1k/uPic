import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { createCipheriv, createDecipheriv, randomBytes } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { build } from 'esbuild';
import { validateRuntimeRequirements } from '../scripts/runtime-requirements.mjs';

const vectors = JSON.parse(await readFile(new URL('fixtures/aead-vectors.json', import.meta.url), 'utf8'));
const input = (value, encoding = 'hex') => ({ value, encoding });
const bytes = value => Buffer.from(value.value, value.encoding);
const algorithm = (family, key) => family === 'aesGCM' ? `aes-${key.length * 8}-gcm` : 'chacha20-poly1305';
let calls = 0;
let omittedNonce = false;
function seal(family, options) {
  calls++;
  omittedNonce = options.nonce === undefined;
  const key = bytes(options.key), nonce = options.nonce ? bytes(options.nonce) : randomBytes(12);
  const cipher = createCipheriv(algorithm(family, key), key, nonce, { authTagLength: 16 });
  cipher.setAAD(bytes(options.aad));
  const ciphertext = Buffer.concat([cipher.update(bytes(options.plaintext)), cipher.final()]);
  return { nonce: nonce.toString(options.encoding), ciphertext: ciphertext.toString(options.encoding),
    tag: cipher.getAuthTag().toString(options.encoding), encoding: options.encoding };
}
function open(family, options) {
  calls++;
  const key = bytes(options.key), box = options.box;
  const cipher = createDecipheriv(algorithm(family, key), key, Buffer.from(box.nonce, box.encoding), { authTagLength: 16 });
  cipher.setAAD(bytes(options.aad));
  cipher.setAuthTag(Buffer.from(box.tag, box.encoding));
  // Keep the update result private until final authentication succeeds.
  const intermediate = cipher.update(Buffer.from(box.ciphertext, box.encoding));
  return Buffer.concat([intermediate, cipher.final()]).toString(options.encoding);
}
const bridge = { base64: value => Buffer.from(value).toString('base64'),
  aesGCMSeal: options => seal('aesGCM', options), aesGCMOpen: options => open('aesGCM', options),
  chachaPolySeal: options => seal('chachaPoly', options), chachaPolyOpen: options => open('chachaPoly', options) };
const built = await build({ entryPoints: [fileURLToPath(new URL('../src/index.mjs', import.meta.url))],
  bundle: true, write: false, platform: 'neutral', format: 'iife', globalName: 'sdk', target: 'es2020' });
const realm = vm.createContext({ uPic: { crypto: bridge } });
vm.runInContext(built.outputFiles[0].text, realm, { timeout: 1000 });
const sdk = realm.sdk;
const sealOptions = vector => ({ key: input(vector.key), plaintext: input(vector.plaintext), nonce: input(vector.nonce), aad: input(vector.aad) });
const fixedBox = (vector, encoding = 'hex') => ({ nonce: Buffer.from(vector.nonce, 'hex').toString(encoding),
  ciphertext: Buffer.from(vector.ciphertext, 'hex').toString(encoding), tag: Buffer.from(vector.tag, 'hex').toString(encoding), encoding });
const flip = value => {
  const b = Buffer.from(value, 'hex');
  if (!b.length) return '01';
  b[0] ^= 1;
  return b.toString('hex');
};

test('AEAD helpers match NIST GCM 128/192/256 and RFC8439 fixed answers in every encoding', () => {
  assert.equal(vectors.length, 20);
  for (const vector of vectors.filter(v => v.valid)) {
    for (const encoding of ['hex', 'base64', 'base64url']) {
      const box = sdk[`${vector.algorithm}Seal`]({ ...sealOptions(vector), encoding });
      assert.deepEqual(box, fixedBox(vector, encoding), vector.name);
      assert.equal(sdk[`${vector.algorithm}Open`]({ key: input(vector.key), aad: input(vector.aad), box, encoding }),
        Buffer.from(vector.plaintext, 'hex').toString(encoding), vector.name);
    }
  }
});

test('NIST invalid-tag records and independent changes to key/nonce/AAD/ciphertext/tag fail authentication', () => {
  for (const vector of vectors.filter(v => !v.valid)) {
    assert.throws(() => sdk.aesGCMOpen({ key: input(vector.key), aad: input(vector.aad), box: fixedBox(vector) }), vector.name);
  }
  for (const vector of vectors.filter(v => v.valid)) {
    const base = { key: input(vector.key), aad: input(vector.aad), box: fixedBox(vector) };
    const corruptions = [{ ...base, key: input(flip(vector.key)) }, { ...base, aad: input(flip(vector.aad)) },
      ...['nonce', 'ciphertext', 'tag'].map(field => ({ ...base, box: { ...base.box, [field]: flip(vector[field]) } }))];
    for (const options of corruptions) assert.throws(() => sdk[`${vector.algorithm}Open`](options), vector.name);
  }
});

test('AEAD wrappers reject bad sizes, ambiguous encodings and unsupported fields before native encryption', () => {
  const vector = vectors.find(v => v.valid && v.key.length === 64 && v.algorithm === 'aesGCM');
  const base = sealOptions(vector), original = calls;
  for (const family of ['aesGCM', 'chachaPoly']) {
    for (const length of [0, 1, 15, 17, 23, 25, 31, 33]) {
      assert.throws(() => sdk[`${family}Seal`]({ ...base, key: input('00'.repeat(length)) }));
    }
    for (const length of [0, 1, 11, 13, 24]) assert.throws(() => sdk[`${family}Seal`]({ ...base, nonce: input('00'.repeat(length)) }));
    for (const options of [null, [], { ...base, plaintext: input('00'.repeat(32769)) },
      { ...base, plaintext: input('😀'.repeat(8193), 'utf8') }, { ...base, aad: input('00'.repeat(32769)) },
      { ...base, aad: null }, { ...base, nonce: null }, { ...base, plaintext: input('Zh==', 'base64') },
      { ...base, plaintext: input('SECRET bad hex') }, { ...base, encoding: 'utf8' }, { ...base, tagLength: 12 },
      { ...base, key: { ...base.key, guess: true } }, { ...base, algorithm: 'xchacha20' }]) {
      assert.throws(() => sdk[`${family}Seal`](options), error => !error.message.includes('SECRET'));
    }
  }
  for (const length of [16, 24]) assert.throws(() => sdk.chachaPolySeal({ ...base, key: input('00'.repeat(length)) }));
  assert.equal(calls, original);
});

test('AEAD open requires a complete bounded box and full tag before reaching native decryption', () => {
  const vector = vectors.find(v => v.algorithm === 'chachaPoly'), box = fixedBox(vector);
  const base = { key: input(vector.key), box, aad: input(vector.aad) }, before = calls;
  for (const family of ['aesGCM', 'chachaPoly']) {
    for (const candidate of [null, [], { ...box, tag: '' }, { ...box, tag: '00'.repeat(15) },
      { ...box, tag: '00'.repeat(17) }, { ...box, nonce: '00'.repeat(11) }, { ...box, nonce: '00'.repeat(13) },
      { ...box, ciphertext: '00'.repeat(32769) }, { ...box, ciphertext: 'ff ' }, { ...box, encoding: undefined },
      { ...box, encoding: 'utf8' }, { ...box, combined: 'no implicit format' }, { ...box, tag: null }]) {
      assert.throws(() => sdk[`${family}Open`]({ ...base, box: candidate }));
    }
    assert.throws(() => sdk[`${family}Open`]({ ...base, aad: input('a'.repeat(32769), 'utf8') }));
  }
  assert.equal(calls, before);
});

test('AEAD defaults request native random nonces and preserve binary/Unicode/NUL metadata at bounds', () => {
  for (const family of ['aesGCM', 'chachaPoly']) {
    const key = input('00'.repeat(32));
    const options = { key, plaintext: input('照片\0😀', 'utf8') };
    const box = sdk[`${family}Seal`](options);
    assert.equal(omittedNonce, true);
    assert.equal(box.encoding, 'base64');
    assert.equal(Buffer.from(box.nonce, 'base64').length, 12);
    assert.equal(Buffer.from(box.tag, 'base64').length, 16);
    assert.equal(sdk[`${family}Open`]({ key, box }), Buffer.from('照片\0😀').toString('base64'));
    for (const length of [0, 1, 15, 16, 17, 63, 64, 65, 32768]) {
      const bytes = Buffer.from(Array.from({ length }, (_, index) => index % 256));
      const data = input(bytes.toString('base64url'), 'base64url');
      const encrypted = sdk[`${family}Seal`]({ key, plaintext: data, aad: data });
      assert.equal(sdk[`${family}Open`]({ key, box: encrypted, aad: data, encoding: 'hex' }), bytes.toString('hex'));
    }
  }
});

test('AEAD capabilities require protocol 2 without promising unsupported ciphers or file transformation', () => {
  for (const capability of ['crypto.aes.gcm', 'crypto.chacha20poly1305']) {
    assert.doesNotThrow(() => validateRuntimeRequirements({ sdkVersion: 2, requiredCapabilities: [capability] }));
    assert.throws(() => validateRuntimeRequirements({ sdkVersion: 1, requiredCapabilities: [capability] }));
  }
  for (const capability of ['crypto.aes.cbc', 'crypto.aes.gcm.truncatedtag', 'crypto.xchacha20poly1305', 'files.encrypt']) {
    assert.throws(() => validateRuntimeRequirements({ sdkVersion: 2, requiredCapabilities: [capability] }));
  }
});

test('authenticated metadata decodes to exact UTF-8 JSON and bad tags never reach text parsing', () => {
  const metadata = { url: 'https://cdn.example.invalid/照片.png', id: '😀\0asset' };
  const key = input('11'.repeat(32));
  for (const family of ['aesGCM', 'chachaPoly']) {
    const box = sdk[`${family}Seal`]({ key, plaintext: input(JSON.stringify(metadata), 'utf8') });
    const decoded = sdk.decodeUTF8(sdk[`${family}Open`]({ key, box }), { encoding: 'base64' });
    assert.deepEqual(JSON.parse(decoded), metadata);
    const changed = { ...box, tag: Buffer.alloc(16).toString(box.encoding) };
    assert.throws(() => sdk.decodeUTF8(sdk[`${family}Open`]({ key, box: changed }), { encoding: 'base64' }));
    const malformed = sdk[`${family}Seal`]({ key, plaintext: input('c0af') });
    assert.throws(() => sdk.decodeUTF8(sdk[`${family}Open`]({ key, box: malformed }), { encoding: 'base64' }), /Invalid UTF-8/);
  }
});
