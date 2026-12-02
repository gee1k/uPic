import test from 'node:test';
import assert from 'node:assert/strict';
import { cp, mkdtemp, readFile, rm, utimes, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import { packagePlugin } from '../scripts/package.mjs';

const sdk = fileURLToPath(new URL('../', import.meta.url));
test('package CLI permits deterministic repeats and requires a version bump or explicit development overwrite for different bytes', async () => {
  const root = await mkdtemp(join(tmpdir(), 'upic-package-immutable-'));
  try {
    const source = join(root, 'source'), out = join(root, 'dist');
    await cp(join(sdk, 'template'), source, { recursive: true });
    const run = (...args) => spawnSync(process.execPath, [join(sdk, 'scripts/package.mjs'), '--plugin', source, '--out', out, ...args], { encoding: 'utf8' });
    const file = join(out, 'example.custom-upload-0.1.0.upicplugin');
    assert.equal(run().status, 0);
    const original = await readFile(file), catalog = await readFile(join(out, 'catalog.json'));
    await utimes(join(source, 'plugin.mjs'), new Date(0), new Date(0));
    assert.equal(run().status, 0);
    assert.deepEqual(await readFile(file), original, 'source filesystem timestamps do not change deterministic ZIP bytes');
    const code = await readFile(join(source, 'plugin.mjs'), 'utf8');
    await writeFile(join(source, 'plugin.mjs'), code.replace("fileField: 'file'", "fileField: 'image'"));
    const rejected = run();
    assert.notEqual(rejected.status, 0);
    assert.match(rejected.stderr, /bump manifest.version.*--overwrite/);
    assert.deepEqual(await readFile(file), original);
    assert.deepEqual(await readFile(join(out, 'catalog.json')), catalog, 'failed package does not rewrite release metadata');
    assert.equal(run('--overwrite').status, 0);
    assert.notDeepEqual(await readFile(file), original);
    const manifest = JSON.parse(await readFile(join(source, 'manifest.json'), 'utf8'));
    manifest.version = '0.1.1';
    await writeFile(join(source, 'manifest.json'), JSON.stringify(manifest));
    assert.equal(run().status, 0);
    assert.ok((await readFile(join(out, 'example.custom-upload-0.1.1.upicplugin'))).length > 0);
  } finally { await rm(root, { recursive: true, force: true }); }
});

test('concurrent identical package writers produce one complete installable archive', async () => {
  const root = await mkdtemp(join(tmpdir(), 'upic-package-concurrent-'));
  try {
    const first = join(root, 'first'), second = join(root, 'second'), out = join(root, 'dist');
    await cp(join(sdk, 'template'), first, { recursive: true });
    await cp(first, second, { recursive: true });
    const [a,b] = await Promise.all([packagePlugin(first, out), packagePlugin(second, out)]);
    assert.equal(a.sha256, b.sha256);
    const { readPackage } = await import('../scripts/update-format.mjs');
    assert.equal(readPackage(await readFile(join(out, a.file))).sha256, a.sha256);
  } finally { await rm(root, { recursive: true, force: true }); }
});
