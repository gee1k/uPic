import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { secureURL, readPackage } from '../scripts/update-format.mjs';
import { createUpdateMetadata, verifyUpdateMetadata } from '../scripts/update-metadata.mjs';
import { manifest, packageBytes } from './fixtures/package.mjs';

const vectors = JSON.parse(readFileSync(new URL('./fixtures/update-urls.json', import.meta.url)));
const valueOf = vector => vector.url ?? vector.prefix + vector.unit.repeat(vector.count) + (vector.suffix ?? '');

test('update URL validation shares native port and UTF-8 boundaries without rewriting query strings', () => {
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

test('manifests, update metadata generation, and verification use the same HTTPS URL gate', () => {
  const archive = packageBytes(manifest());
  for (const vector of vectors) {
    const value = valueOf(vector);
    const offer = { id: 'test.plugin', version: '1.2.3', packageURL: value, sha256: 'a'.repeat(64) };
    const withUpdateURL = packageBytes(manifest({ updateURL: value }));
    if (vector.valid) {
      assert.equal(readPackage(withUpdateURL).manifest.updateURL, value, vector.name);
      assert.equal(verifyUpdateMetadata(createUpdateMetadata(archive, value), archive).packageURL, value, vector.name);
      assert.equal(verifyUpdateMetadata(offer).packageURL, value, vector.name);
    } else {
      assert.throws(() => readPackage(withUpdateURL), undefined, vector.name);
      assert.throws(() => createUpdateMetadata(archive, value), undefined, vector.name);
      assert.throws(() => verifyUpdateMetadata(offer), undefined, vector.name);
    }
  }
});

test('standard GitHub Releases and raw GitHub HTTPS URLs are accepted for update metadata and packages', () => {
  const updateURL = 'https://raw.githubusercontent.com/alice/upic-plugin-demo/main/update.json';
  const archive = packageBytes(manifest({ updateURL }));
  for (const packageURL of [
    'https://github.com/alice/upic-plugin-demo/releases/download/v1.2.3/test.plugin-1.2.3.upicplugin',
    'https://objects.githubusercontent.com/github-production-release-asset-2e65be/12345/asset?X-Amz-Signature=Ab%2Fz%3D',
    'https://plugins.upic.svend.cc/updates/packages/test.plugin-1.2.3.upicplugin',
  ]) {
    const offer = createUpdateMetadata(archive, packageURL);
    assert.equal(offer.releases[0].packageURL, packageURL);
    assert.equal(verifyUpdateMetadata(offer, archive).packageURL, packageURL);
  }
});
