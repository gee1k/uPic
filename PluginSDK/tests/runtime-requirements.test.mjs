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

test('legacy declarations remain compatible and requirements use protocol 2 to fail closed on old hosts', () => {
  for (const requiredCapabilities of [undefined, null, []]) {
    assert.doesNotThrow(() => validateRuntimeRequirements({ sdkVersion: 1, requiredCapabilities }));
  }
  assert.throws(() => validateRuntimeRequirements({ sdkVersion: 1, requiredCapabilities: ['crypto.sha512'] }), /protocol sdkVersion 2/);
  assert.throws(() => validateRuntimeRequirements({ sdkVersion: 1, requiredCapabilities: ['upload.steps'] }), /protocol sdkVersion 2/);
  assert.doesNotThrow(() => validateRuntimeRequirements({ sdkVersion: 2, requiredCapabilities: ['crypto.sha384', 'crypto.sha512', 'upload.steps'] }));
  for (const sdkVersion of [0, 3, 99, '2', null, undefined]) assert.throws(() => validateRuntimeRequirements({ sdkVersion }), /protocol/);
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
      const candidate = { ...original, sdkVersion: 2, requiredCapabilities };
      await writeFile(join(root, 'manifest.json'), JSON.stringify(candidate));
      await assert.rejects(bundlePlugin(root), /requiredCapabilities|runtime capability/);
      assert.throws(() => readPackage(packageBytes(manifest(candidate))), /requiredCapabilities|runtime capability/);
    }
    assert.throws(() => validateRuntimeRequirements({ sdkVersion: 2, requiredCapabilities: new Array(1) }), /requiredCapabilities/);
  } finally { await rm(root, { recursive: true, force: true }); }
});

test('protocol 2 builds and packages standalone synchronous hooks without changing the invocation interface', async () => {
  const root = await mkdtemp(join(tmpdir(), 'upic-protocol2-'));
  try {
    await cp(template, root, { recursive: true });
    const { defaultLocale: _d2, localizations: _l2, ...metadata } = JSON.parse(await readFile(join(root, 'manifest.json'), 'utf8'));
    metadata.sdkVersion = 2;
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
    assert.match(code, /Host protocol 2; hooks ABI 1/);
    const realm = vm.createContext({ uPic: { crypto: {
      digest: (algorithm, text, encoding) => createHash(algorithm).update(text).digest(encoding),
    } } });
    vm.runInContext(code, realm);
    assert.deepEqual(Object.keys(realm).sort(), ['finishUpload', 'prepareUpload', 'uPic']);
    assert.equal(realm.prepareUpload({ objectKey: 'abc' }).headers['x-content-hash'],
      'ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f');
    const artifact = await packagePlugin(root, join(root, 'dist'));
    const installed = readPackage(await readFile(join(root, 'dist', artifact.file))).manifest;
    assert.equal(installed.sdkVersion, 2);
    assert.deepEqual(installed.requiredCapabilities, ['crypto.sha512']);
    await buildPlugin(root, true);
  } finally { await rm(root, { recursive: true, force: true }); }
});
