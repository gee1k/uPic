import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { generateKeyPairSync, sign } from 'node:crypto';
import { secureURL, readPackage } from '../scripts/update-format.mjs';
import { createSignedUpdate, verifySignedUpdate, rawPublicKey } from '../scripts/sign-update.mjs';
import { manifest, packageBytes } from './fixtures/package.mjs';

const vectors = JSON.parse(readFileSync(new URL('./fixtures/update-urls.json', import.meta.url)));
const valueOf = vector => vector.url ?? vector.prefix + vector.unit.repeat(vector.count) + (vector.suffix ?? '');

test('update URL validation shares native port and UTF-8 boundaries without rewriting signed queries', () => {
  assert.equal(vectors.length, 24);
  for (const vector of vectors) {
    const value = valueOf(vector);
    if (vector.valid) assert.equal(secureURL(value), value, vector.name);
    else assert.throws(() => secureURL(value), undefined, vector.name);
    if (vector.name.includes('at 8192')) assert.equal(Buffer.byteLength(value), 8192);
    if (vector.name.includes('above 8192')) assert.ok(Buffer.byteLength(value) > 8192);
  }
  assert.throws(() => secureURL('https://example.invalid/\ud800'), /HTTPS URL/);
});

test('publisher manifests, signing and independent signed-offer validation use the same URL gate', () => {
  const { privateKey } = generateKeyPairSync('ed25519');
  const key = rawPublicKey(privateKey), archive = packageBytes(manifest(key));
  for (const vector of vectors) {
    const value = valueOf(vector);
    const offer = { id: 'test.signed', version: '1.2.3', packageURL: value, sha256: 'a'.repeat(64) };
    // Sign independently so malformed addresses reach verify's validation path.
    const payload = Buffer.from(JSON.stringify(offer));
    const signed = { payload: payload.toString('base64'), signature: sign(null, payload, privateKey).toString('base64') };
    const withUpdateURL = packageBytes(manifest(key, { updateURL: value }));
    if (vector.valid) {
      assert.equal(readPackage(withUpdateURL).manifest.updateURL, value, vector.name);
      assert.equal(verifySignedUpdate(createSignedUpdate(archive, value, privateKey), key, archive).packageURL, value, vector.name);
      assert.equal(verifySignedUpdate(signed, key).packageURL, value, vector.name);
    } else {
      assert.throws(() => readPackage(withUpdateURL), undefined, vector.name);
      assert.throws(() => createSignedUpdate(archive, value, privateKey), undefined, vector.name);
      assert.throws(() => verifySignedUpdate(signed, key), undefined, vector.name);
    }
  }
});
