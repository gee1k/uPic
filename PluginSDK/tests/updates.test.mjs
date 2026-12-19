import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtemp, writeFile, readFile, rm, symlink } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import { createUpdateMetadata, verifyUpdateMetadata } from '../scripts/update-metadata.mjs';
import { readPackage } from '../scripts/update-format.mjs';
import { manifest, packageBytes } from './fixtures/package.mjs';

const url = 'https://github.com/example/test-plugin/releases/download/v1.2.3/test.plugin-1.2.3.upicplugin';
function fixture(overrides) {
  return { archive: packageBytes(manifest({ minHostVersion: undefined, ...overrides })) };
}

test('plain update metadata hashes exact archive bytes and supports GitHub Releases URLs', () => {
  const f = fixture();
  const offer = createUpdateMetadata(f.archive, url);
  assert.deepEqual(offer, {
    id: 'test.plugin',
    version: '1.2.3',
    packageURL: url,
    sha256: createHash('sha256').update(f.archive).digest('hex'),
  });
  assert.deepEqual(Object.keys(offer), ['id', 'version', 'packageURL', 'sha256']);
  assert.deepEqual(verifyUpdateMetadata(offer), offer);
  assert.equal(verifyUpdateMetadata(offer, f.archive).version, '1.2.3');
});

test('altered metadata fields, legacy signed envelopes, and tampered archives fail verification', () => {
  const f = fixture();
  const offer = createUpdateMetadata(f.archive, url);
  assert.throws(() => verifyUpdateMetadata({ ...offer, sha256: '0'.repeat(64) }, f.archive), /does not match/);
  assert.throws(() => verifyUpdateMetadata({ ...offer, id: 'test.other' }, f.archive), /does not match/);
  assert.throws(() => verifyUpdateMetadata({ ...offer, version: '1.2.4' }, f.archive), /does not match/);
  assert.throws(() => verifyUpdateMetadata({ ...offer, sha256: 'not-hex' }), /SHA-256/);
  assert.throws(() => verifyUpdateMetadata({ ...offer, version: '01.2.3' }), /Version/);
  assert.throws(() => verifyUpdateMetadata({ payload: 'e30=', signature: 'AAAA' }), /plugin ID/);
  assert.throws(() => verifyUpdateMetadata(null), /Invalid update metadata/);
  assert.throws(() => verifyUpdateMetadata([]), /Invalid update metadata/);
  const alteredArchive = packageBytes(manifest({ minHostVersion: undefined, description: 'Changed bytes' }));
  assert.throws(() => verifyUpdateMetadata(offer, alteredArchive), /does not match/);
});

test('update metadata requires HTTPS updateURL and HTTPS packageURL without credentials or fragments', () => {
  const f = fixture();
  for (const packageURL of [
    'http://example.invalid/p.upicplugin',
    'https://user:token@example.invalid/p.upicplugin',
    'https://@example.invalid/p.upicplugin',
    'https://example.invalid/p.upicplugin#fragment',
    'https://example.invalid/p.upicplugin#',
  ]) {
    assert.throws(() => createUpdateMetadata(f.archive, packageURL));
  }
  const missingSource = fixture({ updateURL: undefined });
  assert.throws(() => createUpdateMetadata(missingSource.archive, url), /HTTPS/);
  for (const allowedURL of [
    'https://github.com/alice/my-plugin/releases/download/v1.2.3/test.plugin-1.2.3.upicplugin',
    'https://plugins.upic.svend.cc/updates/packages/test.plugin-1.2.3.upicplugin',
  ]) {
    assert.equal(createUpdateMetadata(f.archive, allowedURL).packageURL, allowedURL);
  }
});

test('publishing rejects unsafe paths, duplicate entries and malformed host versions', () => {
  const f = fixture();
  assert.throws(() => readPackage(packageBytes(manifest(), [['../escape', Buffer.from('x')]])), /Unsafe archive path/);
  assert.throws(() => readPackage(packageBytes(manifest(), [['PLUGIN.js', Buffer.from('x')]])), /Duplicate/);
  assert.throws(() => readPackage(packageBytes(manifest({ version: '01.2.3' }))), /Version/);
  assert.throws(() => readPackage(packageBytes(manifest({ minHostVersion: 99 }))), /minHostVersion/);
  const broken = Buffer.from(f.archive);
  broken[45] ^= 0xff;
  assert.throws(() => readPackage(broken), /CRC/);
});

test('credential roles preserve old ABI fields and support arbitrary secret identifier names', () => {
  const field = { id: 'vendorAccountHandle', label: 'Access ID', type: 'secret', required: true };
  for (const credentialRole of [undefined, null, 'identifier', 'secret']) {
    assert.doesNotThrow(() => readPackage(packageBytes(manifest({ fields: [{ ...field, credentialRole }] }))));
  }
  for (const invalid of [
    { ...field, credentialRole: 'oneTimeCode' },
    { ...field, type: 'text', credentialRole: 'identifier' },
  ]) {
    assert.throws(() => readPackage(packageBytes(manifest({ fields: [invalid] }))), /credentialRole/);
  }
});

test('CLI generates, verifies, refuses overwrite without --force, and supports --force', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'upic-update-test-'));
  try {
    const f = fixture();
    const packageFile = join(directory, 'test.plugin-1.2.3.upicplugin');
    const otherPackageFile = join(directory, 'other.upicplugin');
    const output = join(directory, 'update.json');
    await writeFile(packageFile, f.archive);
    await writeFile(otherPackageFile, packageBytes(manifest({ minHostVersion: undefined, description: 'Other bytes' })));
    const cli = fileURLToPath(new URL('../scripts/update-metadata.mjs', import.meta.url));
    const run = (...args) => spawnSync(process.execPath, [cli, ...args], { encoding: 'utf8' });

    const help = run('--help');
    assert.equal(help.status, 0, help.stderr);
    assert.match(help.stdout, /upic-plugin-update generate/);
    assert.match(help.stdout, /upic-plugin-update verify/);

    const generated = run('generate', '--package', packageFile, '--package-url', url, '--out', output);
    assert.equal(generated.status, 0, generated.stderr);
    const written = JSON.parse(await readFile(output, 'utf8'));
    assert.deepEqual(written, {
      id: 'test.plugin',
      version: '1.2.3',
      packageURL: url,
      sha256: createHash('sha256').update(f.archive).digest('hex'),
    });

    const verifiedOnly = run('verify', '--metadata', output);
    assert.equal(verifiedOnly.status, 0, verifiedOnly.stderr);
    assert.equal(verifiedOnly.stdout.trim(), 'Verified test.plugin 1.2.3');

    const verifiedWithPkg = run('verify', '--metadata', output, '--package', packageFile);
    assert.equal(verifiedWithPkg.status, 0, verifiedWithPkg.stderr);
    assert.match(verifiedWithPkg.stdout, /Verified test\.plugin 1\.2\.3 and archive/);

    assert.equal(run('verify', '--metadata', output, '--package', otherPackageFile).status, 1);

    const newURL = 'https://plugins.upic.svend.cc/updates/packages/test.plugin-1.2.3.upicplugin';
    const refused = run('generate', '--package', packageFile, '--package-url', newURL, '--out', output);
    assert.equal(refused.status, 1);
    assert.match(refused.stderr, /--force/);
    assert.equal(JSON.parse(await readFile(output, 'utf8')).packageURL, url);

    const forced = run('generate', '--package', packageFile, '--package-url', newURL, '--out', output, '--force');
    assert.equal(forced.status, 0, forced.stderr);
    assert.equal(JSON.parse(await readFile(output, 'utf8')).packageURL, newURL);

    // Removed Ed25519 commands/flags must fail cleanly.
    assert.equal(run('sign', '--package', packageFile, '--package-url', url, '--out', join(directory, 'bad.json')).status, 1);
    assert.equal(run('public-key').status, 1);
  } finally { await rm(directory, { recursive: true, force: true }); }
});

test('CLI runs reliably when invoked through an executable bin symlink', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'upic-update-symlink-'));
  try {
    const f = fixture();
    const packageFile = join(directory, 'test.plugin-1.2.3.upicplugin');
    const output = join(directory, 'update.json');
    await writeFile(packageFile, f.archive);
    const cli = fileURLToPath(new URL('../scripts/update-metadata.mjs', import.meta.url));
    const binLink = join(directory, 'upic-plugin-update');
    await symlink(cli, binLink);
    const run = (...args) => spawnSync(binLink, args, { encoding: 'utf8' });
    const help = run('--help');
    assert.equal(help.status, 0, help.stderr);
    assert.match(help.stdout, /upic-plugin-update/);
    const generated = run('generate', '--package', packageFile, '--package-url', url, '--out', output);
    assert.equal(generated.status, 0, generated.stderr);
    const verified = run('verify', '--metadata', output, '--package', packageFile);
    assert.equal(verified.status, 0, verified.stderr);
    assert.match(verified.stdout, /Verified test\.plugin 1\.2\.3 and archive/);
  } finally { await rm(directory, { recursive: true, force: true }); }
});

test('minimum host version is validated without a synthetic capability', () => {
  const gated = { minHostVersion: '2.1.3' };
  for (const value of ['2.1', '2.01.3', '2.1.3-rc', 2, null, '1000000000.0.0']) {
    assert.throws(() => readPackage(fixture({ ...gated, minHostVersion: value }).archive), /minHostVersion/);
  }
  assert.doesNotThrow(() => readPackage(fixture({ ...gated, requiredCapabilities: [] }).archive));
  const archive = fixture(gated).archive;
  const index = createUpdateMetadata(archive, url);
  assert.deepEqual(Object.keys(index), ['releases']);
  assert.equal(verifyUpdateMetadata(index, archive).minHostVersion, '2.1.3');
  assert.throws(() => verifyUpdateMetadata(index.releases[0]), /belongs in releases/);
  index.releases[0].minHostVersion = '2.1.2';
  assert.throws(() => verifyUpdateMetadata(index, archive), /does not match/);
});

test('update indexes reject empty releases and partial roots but allow future top-level keys', () => {
  const legacy = createUpdateMetadata(fixture().archive, url);
  const release = { ...legacy, version: '1.2.4', minHostVersion: '2.1.3' };
  assert.throws(() => verifyUpdateMetadata({ ...legacy, releases: [] }), /Invalid releases/);
  for (const [key, value] of Object.entries(release)) {
    assert.throws(() => verifyUpdateMetadata({ [key]: value, releases: [release] }), /Invalid plugin ID|Version/);
  }
  assert.deepEqual(verifyUpdateMetadata({ futureKey: 'ignored', releases: [release] }), release);
});

test('new hosts keep compatible releases while the legacy root stays frozen', () => {
  const old = createUpdateMetadata(fixture().archive, url);
  function update(previous, version, minHostVersion) {
    const { archive } = fixture({ version, minHostVersion });
    return createUpdateMetadata(archive, url.replaceAll('1.2.3', version), previous);
  }
  const first = update(old, '1.2.4', '2.1.3');
  const next = update(first, '1.2.10', '2.10.0');
  const index = update(next, '1.3.0', '2.9.0');
  const { releases, ...legacy } = index;
  assert.deepEqual(legacy, old);
  assert.deepEqual(releases.map(o => o.version), ['1.3.0', '1.2.4']);
  assert.deepEqual(update(index, '1.3.0', '2.9.0'), index);
  assert.throws(() => update(index, '1.3.0', '2.9.1'), /immutable/);
  assert.throws(() => update(index, '1.2.4', '2.1.3'), /downgrade/);
  assert.throws(() => verifyUpdateMetadata({ ...index, releases: [...releases, releases[0]] }), /duplicate/);
});
