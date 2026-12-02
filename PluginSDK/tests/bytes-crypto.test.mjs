import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { createHash, createHmac } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { build } from 'esbuild';
import { validateRuntimeRequirements } from '../scripts/runtime-requirements.mjs';

const fixture = JSON.parse(await readFile(new URL('fixtures/byte-auth-vectors.json', import.meta.url), 'utf8'));
let calls = 0;
const decode = input => {
  assert.equal(input.encoding, 'base64');
  return Buffer.from(input.value, 'base64');
};
const crypto = {
  base64: value => Buffer.from(value, 'utf8').toString('base64'),
  digestBytes: ({ algorithm, data, encoding }) => {
    calls++;
    return createHash(algorithm).update(decode(data)).digest(encoding);
  },
  hmacBytes: ({ algorithm, key, message, encoding }) => {
    calls++;
    return createHmac(algorithm, decode(key)).update(decode(message)).digest(encoding);
  },
};
const built = await build({ entryPoints: [fileURLToPath(new URL('../src/index.mjs', import.meta.url))],
  bundle: true, write: false, platform: 'neutral', format: 'iife', globalName: 'sdk', target: 'es2020' });
const realm = vm.createContext({ uPic: { crypto } });
vm.runInContext(built.outputFiles[0].text, realm, { timeout: 1000 });
const sdk = realm.sdk;
const input = (value, encoding = 'hex') => ({ value, encoding });

test('binary digest/HMAC helpers match independently computed vectors including RFC 4231 case3/4', () => {
  assert.equal(fixture.vectors.length, 26);
  for (const vector of fixture.vectors) {
    for (const sourceEncoding of ['hex', 'base64', 'base64url']) {
      const key = input(Buffer.from(vector.key, 'hex').toString(sourceEncoding), sourceEncoding);
      const message = input(Buffer.from(vector.message, 'hex').toString(sourceEncoding), sourceEncoding);
      for (const encoding of ['hex', 'base64', 'base64url']) {
        assert.equal(sdk.digestBytes({ algorithm: vector.algorithm, data: message, encoding }), Buffer.from(vector.digestHex, 'hex').toString(encoding));
        assert.equal(sdk.hmacBytes({ algorithm: vector.algorithm, key, message, encoding }), Buffer.from(vector.hmacHex, 'hex').toString(encoding));
      }
    }
  }
  assert.equal(fixture.vectors.find(v => v.name === 'rfc4231-case3' && v.algorithm === 'sha256').hmacHex,
    '773ea91e36800e46854db8ebd09181a72959098b3ef8c122d9635514ced565fe');
  assert.equal(fixture.vectors.find(v => v.name === 'rfc4231-case4' && v.algorithm === 'sha256').hmacHex,
    '82558a389a443c0ea4cc819899f2083a85f0faa3e578f8077a2e3ff46729665b');
});

test('UTF-8 and empty inputs preserve NUL and Unicode; maximum metadata bytes are accepted', () => {
  const vector = fixture.vectors.find(v => v.name === 'utf8-nul' && v.algorithm === 'sha256');
  assert.equal(sdk.digestBytes({ algorithm: 'sha256', data: input('照片\0😀', 'utf8') }), vector.digestHex);
  assert.equal(sdk.hmacBytes({ algorithm: 'sha256', key: input('key\0照片😀', 'utf8'), message: input('照片\0😀', 'utf8') }), vector.hmacHex);
  const boundary = input(Buffer.alloc(fixture.boundary.byteCount, fixture.boundary.byte).toString('base64'), 'base64');
  assert.equal(sdk.digestBytes({ algorithm: 'sha256', data: boundary }), fixture.boundary.digestHex);
  assert.equal(sdk.hmacBytes({ algorithm: 'sha256', key: boundary, message: boundary }), fixture.boundary.hmacHex);
});

test('invalid or oversized options are rejected before native authentication and never disclose input', () => {
  const digest = { algorithm: 'sha256', data: input('00') };
  const hmac = { algorithm: 'sha256', key: input('00'), message: input('00') };
  const badInputs = [null, 'text', {}, { value: '00' }, { encoding: 'hex' }, { ...input('00'), typo: true },
    input('+1'), input('-0'), input('0'), input('ff '), input('Zh==', 'base64'), input('Zg', 'base64'),
    input('Zg==\n', 'base64'), input('Zh', 'base64url'), input('/w==', 'base64url'), input('_w==', 'base64'),
    input('\ud800', 'utf8'), input('do-not-print-secret', 'hex'), input('AA', 'latin1'),
    input(Buffer.alloc(32769).toString('base64'), 'base64'), input('f'.repeat(65538)), input('😀'.repeat(8193), 'utf8')];
  const before = calls;
  for (const data of badInputs) {
    assert.throws(() => sdk.digestBytes({ ...digest, data }), error => !error.message.includes('do-not-print-secret'));
    assert.throws(() => sdk.hmacBytes({ ...hmac, key: data }));
    assert.throws(() => sdk.hmacBytes({ ...hmac, message: data }));
  }
  for (const patch of [{ algorithm: 'SHA-256' }, { algorithm: 'sha224' }, { algorithm: null }, { algorithm: undefined },
    { encoding: 'utf8' }, { encoding: null }, { typo: true }]) {
    assert.throws(() => sdk.digestBytes({ ...digest, ...patch }));
    assert.throws(() => sdk.hmacBytes({ ...hmac, ...patch }));
  }
  for (const value of [null, [], 'text']) {
    assert.throws(() => sdk.digestBytes(value)); assert.throws(() => sdk.hmacBytes(value));
  }
  assert.equal(calls, before);
});

test('crypto.bytes uses protocol2 and does not imply streaming or other algorithms', () => {
  assert.doesNotThrow(() => validateRuntimeRequirements({ sdkVersion: 2, requiredCapabilities: ['crypto.bytes'] }));
  assert.throws(() => validateRuntimeRequirements({ sdkVersion: 1, requiredCapabilities: ['crypto.bytes'] }));
  for (const capability of ['crypto.bytes.streaming', 'crypto.sha224', 'crypto.bytes.files']) {
    assert.throws(() => validateRuntimeRequirements({ sdkVersion: 2, requiredCapabilities: [capability] }));
  }
});
