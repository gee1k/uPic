import test from 'node:test';
import assert from 'node:assert/strict';
import { cp, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import { validateManifest, readPackage } from '../scripts/update-format.mjs';
import { bundlePlugin } from '../scripts/build.mjs';
import { manifest, packageBytes } from './fixtures/package.mjs';

const sdkRoot = fileURLToPath(new URL('../', import.meta.url));
const cases = JSON.parse(await readFile(new URL('fixtures/multiline-manifests.json', import.meta.url), 'utf8'));
function metadata(fixture) {
  const field = { id: 'payload', label: 'Payload', type: fixture.type, required: false };
  if (Object.hasOwn(fixture, 'multiline')) field.multiline = fixture.multiline;
  return manifest(undefined, { sdkVersion: fixture.sdkVersion, requiredCapabilities: fixture.requiredCapabilities,
    fields: [field], endpointFields: [] });
}

test('multiline manifest contract agrees with shared native valid and invalid fixtures', () => {
  assert.equal(cases.length, 16);
  for (const fixture of cases) {
    const value = metadata(fixture);
    if (fixture.valid) {
      assert.doesNotThrow(() => validateManifest(value), fixture.name);
      assert.deepEqual(readPackage(packageBytes(value)).manifest, JSON.parse(JSON.stringify(value)));
    } else {
      assert.throws(() => validateManifest(value), /multiline|protocol|runtime capability/, fixture.name);
      assert.throws(() => readPackage(packageBytes(value)), /multiline|protocol|runtime capability/, fixture.name);
    }
  }
});

test('actual build CLI rejects undeclared multiline and packages valid text and secret declarations', async () => {
  const root = await mkdtemp(join(tmpdir(), 'upic-multiline-author-'));
  try {
    await cp(join(sdkRoot, 'template'), root, { recursive: true });
    for (const type of ['text', 'secret']) {
      const value = metadata({ type, multiline: true, sdkVersion: 2 });
      await writeFile(join(root, 'manifest.json'), JSON.stringify(value));
      const rejected = spawnSync(process.execPath, [join(sdkRoot, 'scripts/build.mjs'), '--plugin', root], { encoding: 'utf8' });
      assert.notEqual(rejected.status, 0);
      assert.match(rejected.stderr, /fields\[0\]\.multiline requires sdkVersion 2.*config.multiline/);
      value.requiredCapabilities = ['config.multiline'];
      await writeFile(join(root, 'manifest.json'), JSON.stringify(value));
      const output = join(root, `dist-${type}`);
      const packaged = spawnSync(process.execPath, [join(sdkRoot, 'scripts/package.mjs'), '--plugin', root, '--out', output], { encoding: 'utf8' });
      assert.equal(packaged.status, 0, packaged.stderr);
      const loaded = readPackage(await readFile(join(output, `${value.id}-${value.version}.upicplugin`))).manifest;
      assert.equal(loaded.fields[0].multiline, true);
      assert.equal(loaded.fields[0].type, type);
    }
  } finally { await rm(root, { recursive: true, force: true }); }
});

test('RSA sample explicitly requires multiline support while retaining its crypto requirement', async () => {
  const { manifest: value } = await bundlePlugin(join(sdkRoot, 'examples', 'rsa-metadata'));
  assert.equal(value.fields.find(field => field.id === 'privateKey').multiline, true);
  assert.deepEqual(value.requiredCapabilities, ['crypto.rsa.pkcs1v15.sha256', 'config.multiline']);
});
