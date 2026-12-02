import test from 'node:test';
import assert from 'node:assert/strict';
import { cp, mkdtemp, mkdir, readFile, rm, symlink, writeFile } from 'node:fs/promises';
import { generateKeyPairSync } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { bundlePlugin, buildPlugin } from '../scripts/build.mjs';
import { packagePlugin } from '../scripts/package.mjs';
import { validateManifest, readPackage } from '../scripts/update-format.mjs';
import { parseLocalizationCatalog, readLocalizationFiles, validateLocalizationManifest, localizationLimit } from '../scripts/localization.mjs';
import { createSignedUpdate, verifySignedUpdate, rawPublicKey } from '../scripts/sign-update.mjs';
import { manifest, packageBytes } from './fixtures/package.mjs';

const template = fileURLToPath(new URL('../template/', import.meta.url));
const authorScript = fileURLToPath(new URL('../scripts/build.mjs', import.meta.url));
const sharedCases = JSON.parse(await readFile(new URL('./fixtures/localization-manifests.json', import.meta.url), 'utf8'));
const localized = overrides => manifest(undefined, { sdkVersion: 2, requiredCapabilities: ['metadata.localization'],
  defaultLocale: 'zh-Hans', localizations: { en: 'locales/en.json' },
  fields: [{ id: 'region', label: '区域', type: 'choice', required: true,
    options: [{ value: 'auto', label: '自动' }, { value: 'us-east-1', label: '美国东部' }] }], ...overrides });
const encode = value => Buffer.from(JSON.stringify(value));

test('shared manifest localization declarations match native validity decisions', () => {
  for (const { name, valid, ...declarations } of sharedCases) {
    const metadata = manifest(undefined, declarations);
    if (valid) assert.doesNotThrow(() => validateManifest(metadata), name);
    else assert.throws(() => validateManifest(metadata), undefined, name);
  }
});

test('partial catalogs override only current display slots and keep text literal', () => {
  const metadata = localized();
  const text = { 'plugin.name': 'Upload %@ 100% {name}', 'plugin.description': '',
    'fields.region.label': 'Region', 'fields.region.help': '', 'fields.region.placeholder': '',
    'fields.region.options.auto.label': 'Automatic' };
  assert.deepEqual(parseLocalizationCatalog(encode(text), metadata), text);
  assert.deepEqual(parseLocalizationCatalog(encode({}), metadata), {});
  for (const key of ['plugin.id', 'plugin.publisher', 'plugin.allowedHosts', 'fields.region.defaultValue',
    'fields.missing.label', 'fields.region.options.missing.label', 'config.region', 'secrets.token']) {
    assert.throws(() => parseLocalizationCatalog(encode({ [key]: 'Translation' }), metadata), /unknown display slot/);
  }
});

test('catalog text has bounded Unicode scalar lengths, with empty help but nonempty labels', () => {
  for (const [key, limit, nonempty] of [['plugin.name', 100, true], ['plugin.description', 4000, false],
    ['fields.region.label', 100, true], ['fields.region.help', 4000, false],
    ['fields.region.placeholder', 1000, false], ['fields.region.options.auto.label', 100, true]]) {
    assert.doesNotThrow(() => parseLocalizationCatalog(encode({ [key]: '😀'.repeat(limit) }), localized()), key);
    assert.throws(() => parseLocalizationCatalog(encode({ [key]: '😀'.repeat(limit + 1) }), localized()), /display text/, key);
    if (nonempty) for (const value of ['', ' \t\n']) assert.throws(() => parseLocalizationCatalog(encode({ [key]: value }), localized()), /display text/, key);
    else assert.doesNotThrow(() => parseLocalizationCatalog(encode({ [key]: '' }), localized()), key);
    for (const value of [42, true, null, {}, [], '\ud800']) assert.throws(() => parseLocalizationCatalog(encode({ [key]: value }), localized()), /display text/, key);
  }
});

test('catalog parsing rejects malformed UTF-8, JSON, flat-object violations and oversized input', () => {
  for (const bytes of [Buffer.from(''), Buffer.from('{'), Buffer.from([0xff]), Buffer.from('null'),
    Buffer.from('[]'), Buffer.from('"text"'), Buffer.alloc(localizationLimit + 1, 0x20)]) {
    assert.throws(() => parseLocalizationCatalog(bytes, localized()), /catalog/);
  }
  const exact = Buffer.from('{}' + ' '.repeat(localizationLimit - 2));
  assert.deepEqual(parseLocalizationCatalog(exact, localized()), {});
  assert.throws(() => parseLocalizationCatalog(Buffer.concat([exact, Buffer.from(' ')]), localized()), /size limit/);
});

test('archive and signed-update readers require valid declared catalogs, and authenticate their exact bytes', () => {
  const { privateKey } = generateKeyPairSync('ed25519'), publicKey = rawPublicKey(privateKey);
  const metadata = localized({ updatePublicKey: publicKey });
  const archive = packageBytes(metadata, [['locales/en.json', encode({ 'plugin.name': 'Synthetic upload' })]]);
  const offerURL = 'https://example.invalid/test.signed-1.2.3.upicplugin';
  const envelope = createSignedUpdate(archive, offerURL, privateKey);
  assert.equal(verifySignedUpdate(envelope, publicKey, archive).version, '1.2.3');
  const changed = packageBytes(metadata, [['locales/en.json', encode({ 'plugin.name': 'Changed translation' })]]);
  assert.throws(() => verifySignedUpdate(envelope, publicKey, changed), /does not match/);
  for (const entries of [[], [['locales/en.json', Buffer.from('{')]],
    [['locales/en.json', encode({ 'fields.missing.label': 'Unknown' })]],
    [['locales/en.json', Buffer.alloc(localizationLimit + 1, 0x20)]]]) {
    const invalid = packageBytes(metadata, entries);
    assert.throws(() => readPackage(invalid), /catalog/);
    assert.throws(() => createSignedUpdate(invalid, offerURL, privateKey), /catalog/);
  }
});

/** Only inspect names in deterministic writer output; production ZIP validation lives in readPackage. */
function zipNames(bytes) {
  const end = bytes.length - 22, names = [];
  let cursor = bytes.readUInt32LE(end + 16);
  for (let i = 0; i < bytes.readUInt16LE(end + 10); i++) {
    const length = bytes.readUInt16LE(cursor + 28);
    names.push(bytes.subarray(cursor + 46, cursor + 46 + length).toString('utf8'));
    cursor += 46 + length + bytes.readUInt16LE(cursor + 30) + bytes.readUInt16LE(cursor + 32);
  }
  return names;
}

/** A third-party author copies the packaged template and explicitly opts in to catalogs. */
async function fixture() {
  const root = await mkdtemp(join(tmpdir(), 'upic-localization-'));
  await cp(template, root, { recursive: true });
  const original = JSON.parse(await readFile(join(root, 'manifest.json'), 'utf8'));
  const metadata = { ...original, sdkVersion: 2, requiredCapabilities: ['metadata.localization'],
    defaultLocale: 'zh-Hans', localizations: { 'zh-Hans': 'locales/zh-Hans.json', en: 'locales/en.json' } };
  await writeFile(join(root, 'manifest.json'), JSON.stringify(metadata));
  return { root, metadata };
}

test('copied template locale examples build, package deterministically and exclude undeclared files', async () => {
  const { root, metadata } = await fixture();
  const second = await mkdtemp(join(tmpdir(), 'upic-localization-copy-'));
  try {
    await writeFile(join(root, 'locales', 'unlisted.json'), encode({ 'private.test': 'Never included' }));
    await cp(root, second, { recursive: true });
    const first = await packagePlugin(root, join(root, 'dist'));
    const other = await packagePlugin(second, join(second, 'dist'));
    const bytes = await readFile(join(root, 'dist', first.file));
    assert.deepEqual(bytes, await readFile(join(second, 'dist', other.file)));
    assert.deepEqual(zipNames(bytes), ['locales/en.json', 'locales/zh-Hans.json', 'manifest.json', 'plugin.js']);
    assert.deepEqual(readPackage(bytes).manifest, metadata);
    assert.deepEqual((await readLocalizationFiles(root, metadata)).map(([path]) => path), ['locales/en.json', 'locales/zh-Hans.json']);
    await buildPlugin(root, true);
    await writeFile(join(root, 'locales', 'en.json'), encode({ 'plugin.name': 'Changed translation' }));
    await assert.rejects(packagePlugin(root, join(root, 'dist')), /bump manifest.version/);
  } finally { await Promise.all([rm(root, { recursive: true, force: true }), rm(second, { recursive: true, force: true })]); }
});

test('build and package reject file/directory symlinks rather than following catalogs outside source', async () => {
  const { root, metadata } = await fixture();
  const external = await mkdtemp(join(tmpdir(), 'upic-localization-outside-'));
  try {
    await writeFile(join(external, 'en.json'), encode({ 'plugin.name': 'Outside' }));
    await rm(join(root, 'locales', 'en.json'));
    await symlink(join(external, 'en.json'), join(root, 'locales', 'en.json'));
    await assert.rejects(readLocalizationFiles(root, metadata), /symlink/);
    await assert.rejects(bundlePlugin(root), /symlink/);
    await assert.rejects(packagePlugin(root, join(root, 'dist')), /symlink/);
    await rm(join(root, 'locales'), { recursive: true });
    await symlink(external, join(root, 'locales'));
    await assert.rejects(bundlePlugin(root), /symlink/);
  } finally { await Promise.all([rm(root, { recursive: true, force: true }), rm(external, { recursive: true, force: true })]); }
});

test('build check detects catalog failures and CLI diagnostics never copy translation text', async () => {
  const { root } = await fixture();
  try {
    await buildPlugin(root);
    await writeFile(join(root, 'locales', 'en.json'), '{ "plugin.name": "PUBLIC_SYNTHETIC_SENTINEL"');
    await assert.rejects(buildPlugin(root, true), /valid UTF-8 JSON/);
    const result = spawnSync(process.execPath, [authorScript, '--plugin', root, '--check'], { encoding: 'utf8' });
    assert.equal(result.status, 1);
    assert.match(result.stderr, /Localization catalog must be valid UTF-8 JSON/);
    assert.ok(!result.stderr.includes('PUBLIC_SYNTHETIC_SENTINEL'));
    await rm(join(root, 'locales', 'en.json'));
    await assert.rejects(bundlePlugin(root), /Cannot read declared localization catalogs/);
    await mkdir(join(root, 'locales', 'en.json'));
    await assert.rejects(bundlePlugin(root), /regular file/);
  } finally { await rm(root, { recursive: true, force: true }); }
});

test('declarations retain caller locale mapping order but package paths sort independently', () => {
  const metadata = localized({ localizations: { 'zh-Hans': 'locales/z.json', en: 'locales/a.json' } });
  assert.deepEqual(validateLocalizationManifest(metadata), [['en', 'locales/a.json'], ['zh-Hans', 'locales/z.json']]);
  assert.deepEqual(Object.keys(metadata.localizations), ['zh-Hans', 'en']);
});
