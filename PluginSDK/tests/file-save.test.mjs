import test from 'node:test';
import assert from 'node:assert/strict';
import { cp, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import { validateManifest, readPackage } from '../scripts/update-format.mjs';
import { manifest, packageBytes } from './fixtures/package.mjs';

const sdkRoot = fileURLToPath(new URL('../', import.meta.url));
const cases = JSON.parse(await readFile(new URL('fixtures/file-save-manifests.json', import.meta.url), 'utf8'));

test('file save declarations agree with the native decoder and compatibility gate', () => {
  assert.equal(cases.length, 14);
  for (const fixture of cases) {
    const { name, valid, ...declaration } = fixture;
    const value = manifest(undefined, declaration);
    if (valid) {
      assert.doesNotThrow(() => validateManifest(value), name);
      assert.deepEqual(readPackage(packageBytes(value)).manifest, JSON.parse(JSON.stringify(value)));
    } else {
      assert.throws(() => validateManifest(value), /fileSaveCapability|protocol/, name);
      assert.throws(() => readPackage(packageBytes(value)), /fileSaveCapability|protocol/, name);
    }
  }
});

test('actual build and package CLIs require naming support before accepting either client naming mode', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'upic-file-save-author-'));
  try {
    await cp(join(sdkRoot, 'template'), directory, { recursive: true });
    for (const fileSaveCapability of ['filename', 'objectKey']) {
      const value = manifest(undefined, { sdkVersion: 2, fileSaveCapability });
      await writeFile(join(directory, 'manifest.json'), JSON.stringify(value));
      const rejected = spawnSync(process.execPath, [join(sdkRoot, 'scripts/build.mjs'), '--plugin', directory], { encoding: 'utf8' });
      assert.notEqual(rejected.status, 0);
      assert.match(rejected.stderr, /fileSaveCapability requires sdkVersion 2.*upload.naming/);
      value.requiredCapabilities = ['upload.naming'];
      await writeFile(join(directory, 'manifest.json'), JSON.stringify(value));
      const output = join(directory, `dist-${fileSaveCapability}`);
      const packaged = spawnSync(process.execPath, [join(sdkRoot, 'scripts/package.mjs'), '--plugin', directory, '--out', output], { encoding: 'utf8' });
      assert.equal(packaged.status, 0, packaged.stderr);
      const actual = readPackage(await readFile(join(output, `${value.id}-${value.version}.upicplugin`))).manifest;
      assert.equal(actual.fileSaveCapability, fileSaveCapability);
      assert.deepEqual(actual.requiredCapabilities, ['upload.naming']);
    }
  } finally { await rm(directory, { recursive: true, force: true }); }
});
