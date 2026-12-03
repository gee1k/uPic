import test from 'node:test';
import assert from 'node:assert/strict';
import { generateKeyPairSync, createHash, verify } from 'node:crypto';
import { mkdtemp, writeFile, readFile, rm, symlink } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import { createSignedUpdate, verifySignedUpdate, rawPublicKey } from '../scripts/sign-update.mjs';
import { readPackage } from '../scripts/update-format.mjs';
import { manifest, packageBytes } from './fixtures/package.mjs';

const url = 'https://example.invalid/test.signed-1.2.3.upicplugin';
function fixture(overrides) {
  const { privateKey, publicKey } = generateKeyPairSync('ed25519');
  const key = rawPublicKey(privateKey), archive = packageBytes(manifest(key, overrides));
  return { privateKey, publicKey, key, archive };
}

test('signed metadata validates independently with Node crypto and hashes exact archive bytes', () => {
  const f = fixture(), envelope = createSignedUpdate(f.archive, url, f.privateKey);
  const payload = Buffer.from(envelope.payload, 'base64'), signature = Buffer.from(envelope.signature, 'base64');
  assert.equal(verify(null, payload, f.publicKey, signature), true);
  assert.deepEqual(JSON.parse(payload), { id: 'test.signed', version: '1.2.3', packageURL: url,
    sha256: createHash('sha256').update(f.archive).digest('hex') });
  assert.equal(verifySignedUpdate(envelope, f.key, f.archive).version, '1.2.3');
});

test('altered payload, signature, key and archive fail verification', () => {
  const f = fixture(), envelope = createSignedUpdate(f.archive, url, f.privateKey);
  const payload = Buffer.from(Buffer.from(envelope.payload, 'base64').toString('utf8') + ' ').toString('base64');
  assert.throws(() => verifySignedUpdate({ ...envelope, payload }, f.key), /Signature verification failed/);
  assert.throws(() => verifySignedUpdate({ ...envelope, signature: Buffer.alloc(64).toString('base64') }, f.key), /Signature verification failed/);
  assert.throws(() => verifySignedUpdate(envelope, fixture().key), /Signature verification failed/);
  const alteredArchive = packageBytes(manifest(f.key, { description: 'Changed bytes' }));
  assert.throws(() => verifySignedUpdate(envelope, f.key, alteredArchive), /does not match/);
  assert.throws(() => verifySignedUpdate({ ...envelope, signature: '!' }, f.key), /encoding/);
});

test('publisher metadata must declare the actual signer and secure update locations', () => {
  const f = fixture();
  for (const packageURL of ['http://example.invalid/p.zip', 'https://user:token@example.invalid/p.zip', 'https://@example.invalid/p.zip', 'https://example.invalid/p.zip#fragment', 'https://example.invalid/p.zip#']) {
    assert.throws(() => createSignedUpdate(f.archive, packageURL, f.privateKey));
  }
  assert.throws(() => createSignedUpdate(f.archive, url, fixture().privateKey), /does not match the signing key/);
  const missingSource = fixture({ updateURL: undefined });
  assert.throws(() => createSignedUpdate(missingSource.archive, url, missingSource.privateKey), /HTTPS/);
  const rsa = generateKeyPairSync('rsa', { modulusLength: 2048 });
  assert.throws(() => createSignedUpdate(f.archive, url, rsa.privateKey), /Ed25519/);
});

test('publishing rejects unsafe paths, duplicate entries and unsupported protocol versions', () => {
  const f = fixture();
  assert.throws(() => readPackage(packageBytes(manifest(f.key), [['../escape', Buffer.from('x')]])), /Unsafe archive path/);
  assert.throws(() => readPackage(packageBytes(manifest(f.key), [['PLUGIN.js', Buffer.from('x')]])), /Duplicate/);
  assert.throws(() => readPackage(packageBytes(manifest(f.key, { version: '01.2.3' }))), /Version/);
  assert.throws(() => readPackage(packageBytes(manifest(f.key, { sdkVersion: 99 }))), /protocol/);
  const broken = Buffer.from(f.archive); broken[45] ^= 0xff;
  assert.throws(() => readPackage(broken), /CRC/);
});

test('credential roles preserve old ABI fields and support arbitrary secret identifier names', () => {
  const key = fixture().key;
  const field = { id: 'vendorAccountHandle', label: 'Access ID', type: 'secret', required: true };
  for (const credentialRole of [undefined, null, 'identifier', 'secret']) {
    assert.doesNotThrow(() => readPackage(packageBytes(manifest(key, { fields: [{ ...field, credentialRole }] }))));
  }
  for (const invalid of [{ ...field, credentialRole: 'oneTimeCode' },
    { ...field, type: 'text', credentialRole: 'identifier' }]) {
    assert.throws(() => readPackage(packageBytes(manifest(key, { fields: [invalid] }))), /credentialRole/);
  }
});

test('CLI exports public key, signs, verifies and refuses output overwrite without leaking private material', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'upic-signing-test-'));
  try {
    const f = fixture(), keyFile = join(directory, 'test-key.pem'), packageFile = join(directory, 'test.upicplugin'), output = join(directory, 'update.json');
    const pem = f.privateKey.export({ format: 'pem', type: 'pkcs8' });
    await writeFile(keyFile, pem, { mode: 0o600 }); await writeFile(packageFile, f.archive);
    const cli = fileURLToPath(new URL('../scripts/sign-update.mjs', import.meta.url));
    const run = (...args) => spawnSync(process.execPath, [cli, ...args], { encoding: 'utf8' });
    assert.equal(run('public-key', '--private-key', keyFile).stdout.trim(), f.key);
    const signed = run('sign', '--private-key', keyFile, '--package', packageFile, '--package-url', url, '--out', output);
    assert.equal(signed.status, 0, signed.stderr); assert.ok(!signed.stdout.includes('PRIVATE KEY'));
    assert.equal(run('verify', '--metadata', output, '--public-key', f.key, '--package', packageFile).status, 0);
    assert.equal(run('verify', '--metadata', output, '--public-key', fixture().key).status, 1);
    assert.equal(run('sign', '--private-key', keyFile, '--package', packageFile, '--package-url', url, '--out', keyFile).status, 1);
    assert.equal(await readFile(keyFile, 'utf8'), pem);
  } finally { await rm(directory, { recursive: true, force: true }); }
});

test('CLI runs reliably when invoked through an executable bin symlink', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'upic-signing-symlink-'));
  try {
    const f = fixture(), keyFile = join(directory, 'test-key.pem'), packageFile = join(directory, 'test.upicplugin'), output = join(directory, 'update.json');
    await writeFile(keyFile, f.privateKey.export({ format: 'pem', type: 'pkcs8' }), { mode: 0o600 });
    await writeFile(packageFile, f.archive);
    const cli = fileURLToPath(new URL('../scripts/sign-update.mjs', import.meta.url));
    const binLink = join(directory, 'upic-plugin-sign');
    await symlink(cli, binLink);
    const run = (...args) => spawnSync(binLink, args, { encoding: 'utf8' });
    const pub = run('public-key', '--private-key', keyFile);
    assert.equal(pub.status, 0, pub.stderr);
    assert.equal(pub.stdout.trim(), f.key);
    const signed = run('sign', '--private-key', keyFile, '--package', packageFile, '--package-url', url, '--out', output);
    assert.equal(signed.status, 0, signed.stderr);
    const verified = run('verify', '--metadata', output, '--public-key', f.key, '--package', packageFile);
    assert.equal(verified.status, 0, verified.stderr);
    assert.match(verified.stdout, /Verified test\.signed 1\.2\.3 and archive/);
  } finally { await rm(directory, { recursive: true, force: true }); }
});
