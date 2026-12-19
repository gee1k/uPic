import test from 'node:test';
import assert from 'node:assert/strict';
import { cp, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';
import vm from 'node:vm';
import { validateRuntimeRequirements } from '../scripts/runtime-requirements.mjs';
import { bundlePlugin, buildPlugin } from '../scripts/build.mjs';
import { packagePlugin } from '../scripts/package.mjs';
import { readPackage } from '../scripts/update-format.mjs';
import { manifest, packageBytes } from './fixtures/package.mjs';

const template = fileURLToPath(new URL('../template/', import.meta.url));

test('native requirements are independent of the minimum host version', () => {
  for (const requiredCapabilities of [undefined, null, [], ['crypto.sha384', 'crypto.sha512', 'upload.steps']]) {
    assert.doesNotThrow(() => validateRuntimeRequirements({ requiredCapabilities, minHostVersion: '2.1.3' }));
  }
  const legacy = manifest({ minHostVersion: undefined, sdkVersion: 2, requiredCapabilities: ['crypto.sha512'] });
  assert.deepEqual(readPackage(packageBytes(legacy)).manifest.requiredCapabilities, ['crypto.sha512']);
});

test('the authoring tools require a minimum host and reject obsolete manifest keys', async () => {
  const root = await mkdtemp(join(tmpdir(), 'upic-minimum-'));
  try {
    await cp(template, root, { recursive: true });
    for (const [overrides, reason] of [[{ minHostVersion: undefined }, /minHostVersion/], [{ sdkVersion: 2 }, /sdkVersion/]]) {
      await writeFile(join(root, 'manifest.json'), JSON.stringify(manifest(overrides)));
      await assert.rejects(bundlePlugin(root), reason);
    }
  } finally { await rm(root, { recursive: true, force: true }); }
});

test('build and archive validation reject unknown, duplicate, malformed and excessive runtime requirements', async () => {
  const root = await mkdtemp(join(tmpdir(), 'upic-requirements-'));
  try {
    await cp(template, root, { recursive: true });
    const { defaultLocale: _d1, localizations: _l1, ...original } = JSON.parse(await readFile(join(root, 'manifest.json'), 'utf8'));
    for (const requiredCapabilities of [
      ['crypto.rsa'], ['crypto.sha512', 'crypto.sha512'], 'crypto.sha512', [42], ['Crypto.sha512'],
      ['crypto.sha512\n'], ['crypto.' + 'a'.repeat(60)], Array.from({ length: 33 }, (_, index) => `crypto.test${index}`),
    ]) {
      const candidate = { ...original, requiredCapabilities };
      await writeFile(join(root, 'manifest.json'), JSON.stringify(candidate));
      await assert.rejects(bundlePlugin(root), /requiredCapabilities|runtime capability/);
      assert.throws(() => readPackage(packageBytes(manifest(candidate))), /requiredCapabilities|runtime capability/);
    }
    assert.throws(() => validateRuntimeRequirements({ requiredCapabilities: new Array(1) }), /requiredCapabilities/);
  } finally { await rm(root, { recursive: true, force: true }); }
});

test('the SDK builds and packages standalone synchronous hooks without changing the invocation interface', async () => {
  const root = await mkdtemp(join(tmpdir(), 'upic-hooks-'));
  try {
    await cp(template, root, { recursive: true });
    const { defaultLocale: _d2, localizations: _l2, ...metadata } = JSON.parse(await readFile(join(root, 'manifest.json'), 'utf8'));
    metadata.requiredCapabilities = ['crypto.sha512'];
    await writeFile(join(root, 'manifest.json'), JSON.stringify(metadata));
    await writeFile(join(root, 'plugin.mjs'), `
      import { digest } from '@upic/plugin-sdk';
      export function prepareUpload(ctx) {
        return { url: 'https://upload.example.invalid/file', method: 'PUT',
          headers: { 'x-content-hash': digest('sha512', ctx.objectKey) }, body: { kind: 'file' }, idempotent: true };
      }
      export function finishUpload(ctx) { return {url: 'https://cdn.example.invalid/file'}; }
    `);
    const { code } = await bundlePlugin(root);
    assert.match(code, /Generated from plugin.mjs/);
    const realm = vm.createContext({ uPic: { crypto: {
      digest: (algorithm, text, encoding) => createHash(algorithm).update(text).digest(encoding),
    } } });
    vm.runInContext(code, realm);
    assert.deepEqual(Object.keys(realm).sort(), ['finishUpload', 'prepareUpload', 'uPic']);
    assert.equal(realm.prepareUpload({ objectKey: 'abc' }).headers['x-content-hash'],
      'ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f');
    const artifact = await packagePlugin(root, join(root, 'dist'));
    const installed = readPackage(await readFile(join(root, 'dist', artifact.file))).manifest;
    assert.equal(installed.minHostVersion, metadata.minHostVersion);
    assert.ok(!('sdkVersion' in installed) && !('sdkVersion' in artifact));
    assert.deepEqual(installed.requiredCapabilities, ['crypto.sha512']);
    await buildPlugin(root, true);
  } finally { await rm(root, { recursive: true, force: true }); }
});
