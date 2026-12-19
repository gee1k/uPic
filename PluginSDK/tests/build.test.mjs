import test from 'node:test';
import assert from 'node:assert/strict';
import { cp, mkdtemp, mkdir, readFile, rm, stat, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import vm from 'node:vm';
import { bundlePlugin, officialDirectories } from '../scripts/build.mjs';
import { readPackage } from '../scripts/update-format.mjs';

const sdkRoot = fileURLToPath(new URL('../', import.meta.url));
const template = join(sdkRoot, 'template');

/** Create a temporary plugin fixture outside the official repository's source tree. */
async function fixture() {
  const root = await mkdtemp(join(tmpdir(), 'upic-esm-'));
  const directory = join(root, 'my-plugin');
  await cp(template, directory, { recursive: true });
  return { root, directory, cleanup: () => rm(root, { recursive: true, force: true }) };
}

/** Run a CLI without invoking a shell, so arguments stay literal. */
function cli(script, ...args) {
  const result = spawnSync(process.execPath, [join(sdkRoot, 'scripts', script), ...args], { encoding: 'utf8' });
  assert.equal(result.status, 0, result.stderr);
  return result;
}

test('every official bundle contains only its own protocol and actually used generic helpers', async () => {
  const markers = {
    s3: 'AWS4-HMAC-SHA256',
    oss: 'OSS4-HMAC-SHA256',
    cos: 'q-sign-algorithm=sha1',
    qiniu: 'function uploadToken(',
    see: 'S.EE did not confirm',
    imgur: 'Imgur did not confirm',
    github: 'X-GitHub-Api-Version',
    lsky: 'Lsky Pro did not confirm',
    webdav: 'WebDAV username cannot contain a colon',
    'custom-http': 'Custom HTTP method must be POST or PUT',
  };
  const directories = await officialDirectories();
  assert.equal(directories.length, 10);
  for (const directory of directories) {
    const name = directory.split('/').at(-1);
    const { code, metafile, manifest } = await bundlePlugin(directory);
    assert.equal(code, await readFile(join(directory, 'plugin.js'), 'utf8'));
    for (const [provider, marker] of Object.entries(markers)) {
      assert.equal(code.includes(marker), provider === name, `${name}: protocol boundary for ${provider}`);
    }
    assert.ok(!code.includes('UPicSDK'), 'no all-provider global SDK');
    for (const unused of ['function convertBytes(', 'function queryString(', 'function responseHeader(',
      'function randomBytes(', 'function hkdfSHA256(', 'function rsaSign(', 'function aesGCMSeal(', 'function chachaPolyOpen(']) {
      assert.ok(!code.includes(unused), `${name}: unused general helper ${unused}`);
    }
    for (const [path, contribution] of Object.entries(Object.values(metafile.outputs)[0].inputs)) {
      if (!contribution.bytesInOutput || path === 'abi-entry.mjs') continue;
      const absolute = resolve(directory, path);
      assert.ok(absolute.startsWith(directory + '/') || absolute.startsWith(join(sdkRoot, 'src') + '/'), absolute);
    }
    const realm = vm.createContext({});
    vm.runInContext(code, realm);
    const expectedGlobals = manifest.requiredCapabilities?.includes('object.delete')
      ? ['finishDelete', 'finishUpload', 'prepareDelete', 'prepareUpload']
      : ['finishUpload', 'prepareUpload'];
    assert.deepEqual(Object.keys(realm).sort(), expectedGlobals);
    if (['see', 'imgur', 'github', 'lsky', 'custom-http'].includes(name)) {
      for (const unused of ['function hmac(', 'function digest(', 'function hexBase64(']) {
        assert.ok(!code.includes(unused), `${name}: unused helper ${unused}`);
      }
    }
    if (name === 'see' || name === 'imgur') {
      assert.ok(!code.includes('function endpoint('), `${name}: unused helper function endpoint(`);
    }
  }
});

test('copied third-party source supports local modules, two hooks and deterministic build/package CLIs', async () => {
  const f = await fixture();
  try {
    await mkdir(join(f.directory, 'private'));
    await writeFile(join(f.directory, 'private', 'headers.mjs'), 'export const authorizationHeader = "Authorization";\nexport const unused = "UNUSED_LOCAL_SENTINEL";\n');
    const original = await readFile(join(f.directory, 'plugin.mjs'), 'utf8');
    await writeFile(join(f.directory, 'plugin.mjs'), "import { authorizationHeader } from './private/headers.mjs';\n" + original.replace('Authorization: `Bearer', '[authorizationHeader]: `Bearer'));
    const second = join(f.root, 'nested', 'copied-plugin');
    await cp(f.directory, second, { recursive: true });
    cli('build.mjs', '--plugin', f.directory);
    cli('build.mjs', '--plugin', f.directory, '--check');
    cli('build.mjs', '--plugin', second);
    const code = await readFile(join(f.directory, 'plugin.js'), 'utf8');
    assert.equal(code, await readFile(join(second, 'plugin.js'), 'utf8'), 'absolute source location does not change bytes');
    assert.ok(!code.includes('UNUSED_LOCAL_SENTINEL'));
    const realm = vm.createContext({});
    vm.runInContext(code, realm);
    const context = { config: { endpoint: 'https://upload.example.invalid/upload' }, secrets: { token: 'fixture' },
      file: { name: 'file.png', mimeType: 'image/png', size: 0, sha256: 'a'.repeat(64), md5: 'b'.repeat(32) },
      nowSeconds: 1, timestamp: '1970-01-01T00:00:01Z', objectKey: 'file.png' };
    const prepared = realm.prepareUpload(context);
    assert.equal(prepared.headers.Authorization, 'Bearer fixture');
    assert.equal(realm.finishUpload({ ...context, prepared, response: { status: 201, headers: {}, body: '{"url":"https://cdn.example.invalid/file.png"}' } }).url,
      'https://cdn.example.invalid/file.png');
    const out1 = join(f.root, 'output-one'), out2 = join(f.root, 'output-two');
    cli('package.mjs', '--plugin', f.directory, '--out', out1);
    cli('package.mjs', '--plugin', second, '--out', out2);
    const filename = 'example.custom-upload-0.1.0.upicplugin';
    const archive = await readFile(join(out1, filename));
    assert.deepEqual(archive, await readFile(join(out2, filename)), 'identical inputs make identical ZIP bytes');
    assert.equal(readPackage(archive).manifest.id, 'example.custom-upload');
  } finally { await f.cleanup(); }
});

test('bundler refuses runtime loading, Node imports and cross-plugin source dependencies', async () => {
  const f = await fixture();
  try {
    const original = await readFile(join(f.directory, 'plugin.mjs'), 'utf8');
    for (const invalid of [
      "import fs from 'node:fs'; void fs;\n",
      "const bad = import('./extra.mjs');\n",
      "const bad = require('./extra.mjs');\n",
      "import '../outside.mjs';\n",
    ]) {
      await writeFile(join(f.directory, 'extra.mjs'), 'export const value = 1;');
      await writeFile(join(f.root, 'outside.mjs'), 'export const bad = true;');
      await writeFile(join(f.directory, 'plugin.mjs'), invalid + original);
      await assert.rejects(bundlePlugin(f.directory), /Runtime module loading|Only @upic|inside this plugin/);
    }
  } finally { await f.cleanup(); }
});

test('missing ABI hooks and stale generated outputs are diagnosed', async () => {
  const f = await fixture();
  try {
    await writeFile(join(f.directory, 'plugin.mjs'), 'export function prepareUpload() { return {}; }');
    await assert.rejects(bundlePlugin(f.directory), /finishUpload must export/);
    await cp(join(template, 'plugin.mjs'), join(f.directory, 'plugin.mjs'));
    cli('build.mjs', '--plugin', f.directory);
    await writeFile(join(f.directory, 'plugin.js'), '// stale\n');
    const result = spawnSync(process.execPath, [join(sdkRoot, 'scripts/build.mjs'), '--plugin', f.directory, '--check'], { encoding: 'utf8' });
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /generated plugin.js is stale/);
  } finally { await f.cleanup(); }
});

// Resolving the package by name matters: templates must not rely on repository-relative imports.
test('external authoring resolves the SDK package and checks JSDoc without DOM or Node ambient APIs', async () => {
  const f = await fixture();
  try {
    await mkdir(join(f.directory, 'node_modules', '@upic'), { recursive: true });
    await symlink(sdkRoot, join(f.directory, 'node_modules', '@upic', 'plugin-sdk'), 'dir');
    const compiler = join(sdkRoot, 'node_modules', 'typescript', 'bin', 'tsc');
    const run = () => spawnSync(process.execPath, [compiler, '--project', join(f.directory, 'tsconfig.json')], { encoding: 'utf8' });
    const valid = run();
    assert.equal(valid.status, 0, valid.stdout + valid.stderr);
    const source = await readFile(join(f.directory, 'plugin.mjs'), 'utf8');
    await writeFile(join(f.directory, 'plugin.mjs'), source.replace("idempotent: false", "idempotent: 'not-a-boolean'"));
    const invalid = run();
    assert.notEqual(invalid.status, 0);
    assert.match(invalid.stdout + invalid.stderr, /not assignable to type 'boolean'/);
    await writeFile(join(f.directory, 'plugin.mjs'), source + '\n' + [
      "import { jsonResponse as checkedJSON, queryString } from '@upic/plugin-sdk';",
      "checkedJSON({ status: 200, headers: {}, body: '{}' }).url.toLowerCase();",
      "queryString([['count', 42]]);",
      "/** @type {import('@upic/plugin-sdk').UPicRuntimeCapability} */ const unavailable = 'crypto.rsa';",
    ].join('\n'));
    const unsafeResponse = run();
    assert.notEqual(unsafeResponse.status, 0);
    assert.match(unsafeResponse.stdout + unsafeResponse.stderr, /type 'unknown'/);
    assert.match(unsafeResponse.stdout + unsafeResponse.stderr, /Type 'number' is not assignable to type 'string'/);
    assert.match(unsafeResponse.stdout + unsafeResponse.stderr, /crypto\.rsa/);
  } finally { await f.cleanup(); }
});

test('AST validation rejects literal and variable runtime loading before esbuild can leave it unresolved', async () => {
  const f = await fixture();
  try {
    for (const expression of [
      "import(ctx.config.module)", "import(`./${ctx.config.module}.mjs`)",
      "require(ctx.config.module)", "require.resolve(ctx.config.module)",
    ]) {
      await writeFile(join(f.directory, 'plugin.mjs'),
        `export function prepareUpload(ctx) { return ${expression}; }\nexport function finishUpload(ctx) { return {}; }`);
      await assert.rejects(bundlePlugin(f.directory), /Runtime module loading is not supported/, expression);
    }
    await writeFile(join(f.directory, 'helper.mjs'), 'export const load = name => import(name);');
    await writeFile(join(f.directory, 'plugin.mjs'),
      "import { load } from './helper.mjs';\nexport function prepareUpload(ctx) { return load(ctx.config.module); }\nexport function finishUpload(ctx) { return {}; }");
    await assert.rejects(bundlePlugin(f.directory), /Runtime module loading is not supported/);
  } finally { await f.cleanup(); }
});

test('ABI entry exports must be synchronous functions whose bindings are not reassigned', async () => {
  const f = await fixture();
  try {
    const finish = 'export function finishUpload(ctx) { return {}; }';
    for (const declaration of [
      'export async function prepareUpload(ctx) { return {}; }',
      'export function* prepareUpload(ctx) { yield {}; }',
      'export const prepareUpload = async ctx => ({});',
      'export const prepareUpload = {};',
      'export const prepareUpload = 42;',
      'export let prepareUpload = ctx => ({});',
      'export function prepareUpload(ctx) { return {}; } prepareUpload = 42;',
    ]) {
      await writeFile(join(f.directory, 'plugin.mjs'), `${declaration}\n${finish}`);
      await assert.rejects(bundlePlugin(f.directory), /prepareUpload must|prepareUpload binding/, declaration);
    }
    await writeFile(join(f.directory, 'plugin.mjs'),
      'export function prepareUpload(ctx) { return {}; }\nexport async function finishUpload(ctx) { return {}; }');
    await assert.rejects(bundlePlugin(f.directory), /finishUpload must be a synchronous/);
  } finally { await f.cleanup(); }
});

test('local export aliases and const function expressions remain supported without executing source', async () => {
  const f = await fixture();
  try {
    await writeFile(join(f.directory, 'plugin.mjs'), `
      throw new Error('This authoring test must never execute plugin source in Node');
      const prepare = ctx => ({});
      const finish = function (ctx) { return {}; };
      export { prepare as prepareUpload, finish as finishUpload };
    `);
    const { code } = await bundlePlugin(f.directory);
    assert.ok(code.includes('globalThis.prepareUpload'));
  } finally { await f.cleanup(); }
});

test('unsupported free host globals fail while local names and object property names do not', async () => {
  const f = await fixture();
  try {
    for (const expression of [
      'fetch(ctx.config.endpoint)', 'process.cwd()', 'Buffer.from("x")', 'new URL(ctx.config.endpoint)',
      'setTimeout(() => {}, 1)', 'globalThis.fetch(ctx.config.endpoint)', 'Promise.resolve({})', 'eval(ctx.config.code)',
    ]) {
      await writeFile(join(f.directory, 'plugin.mjs'),
        `export function prepareUpload(ctx) { return ${expression}; }\nexport function finishUpload(ctx) { return {}; }`);
      await assert.rejects(bundlePlugin(f.directory), /Unsupported global/, expression);
    }
    await writeFile(join(f.directory, 'plugin.mjs'), `
      const fetch = value => ({ value });
      export function prepareUpload(ctx) { return fetch(ctx.config.endpoint); }
      export function finishUpload(ctx) { const value = { process: 1 }; return { value: value.process }; }
    `);
    await assert.doesNotReject(bundlePlugin(f.directory));
  } finally { await f.cleanup(); }
});


test('canonical entry symlinks retain all hook checks without changing valid local-module support', async () => {
  const f = await fixture();
  try {
    await rm(join(f.directory, 'plugin.mjs'));
    const actual = join(f.directory, 'actual-entry.mjs');
    await symlink('actual-entry.mjs', join(f.directory, 'plugin.mjs'));
    for (const declaration of [
      'export async function prepareUpload(ctx) { return {}; }',
      'export const prepareUpload = {};',
    ]) {
      await writeFile(actual, `${declaration}\nexport function finishUpload(ctx) { return {}; }`);
      await assert.rejects(bundlePlugin(f.directory), /prepareUpload must/);
    }
    await cp(join(template, 'plugin.mjs'), actual);
    await assert.doesNotReject(bundlePlugin(f.directory));
  } finally { await f.cleanup(); }
});

test('a real npm tarball consumer typechecks every public export and runs all three npx bins', async () => {
  const f = await fixture();
  try {
    await writeFile(join(f.directory, 'package.json'), JSON.stringify({ name: 'upic-external-author-test', version: '1.0.0', private: true }));
    const run = (command, args, cwd = f.directory) => {
      const result = spawnSync(command, args, { cwd, encoding: 'utf8', timeout: 30_000 });
      assert.equal(result.status, 0, result.stdout + result.stderr);
      return result.stdout;
    };
    // A packed dependency must work without a symlink back to repository node_modules.
    // npm pack also verifies the generated declarations through its real prepack hook.
    const packed = JSON.parse(run('npm', ['pack', '--offline', '--json', '--pack-destination', f.root], sdkRoot));
    const pack = Array.isArray(packed) ? packed[0] : packed;
    const tarball = join(f.root, pack.filename);
    const tarListing = run('tar', ['-tvzf', tarball], f.root);
    for (const binScript of ['scripts/build.mjs', 'scripts/package.mjs', 'scripts/update-metadata.mjs']) {
      assert.ok(pack.files.some(file => file.path === binScript), `CLI bin script is shipped: ${binScript}`);
      assert.match(tarListing, new RegExp(`^-[rwx-]{2}x.*package/${binScript.replace('.', '\\.')}$`, 'm'), `Tarball entry is executable: ${binScript}`);
    }
    assert.ok(!pack.files.some(file => file.path === 'scripts/sign-update.mjs'), 'Removed sign-update.mjs is not shipped');
    const install = spawnSync('npm', ['install', '--offline', '--ignore-scripts', '--no-audit', '--no-fund', '--save-dev',
      tarball, 'typescript@7.0.2'], { cwd: f.directory, encoding: 'utf8', timeout: 30_000 });
    if (install.status !== 0) {
      assert.match(install.stdout + install.stderr, /ENOTCACHED/, install.stdout + install.stderr);
      // When the global npm cache is cold, extract the real packed tarball and
      // copy pinned dependencies into the external fixture without symlinking back.
      const modules = join(f.directory, 'node_modules');
      const installedDir = join(modules, '@upic', 'plugin-sdk');
      await mkdir(installedDir, { recursive: true });
      run('tar', ['-xzf', tarball, '-C', installedDir, '--strip-components=1']);
      for (const dependency of ['acorn', 'esbuild', '@esbuild', 'eslint-scope', 'esrecurse', 'estraverse', 'typescript', '@typescript']) {
        await cp(join(sdkRoot, 'node_modules', dependency), join(modules, dependency), { recursive: true, dereference: true });
      }
      const bin = join(modules, '.bin');
      await mkdir(bin, { recursive: true });
      await symlink('../@upic/plugin-sdk/scripts/build.mjs', join(bin, 'upic-plugin-build'));
      await symlink('../@upic/plugin-sdk/scripts/package.mjs', join(bin, 'upic-plugin-package'));
      await symlink('../@upic/plugin-sdk/scripts/update-metadata.mjs', join(bin, 'upic-plugin-update'));
      await symlink('../typescript/bin/tsc', join(bin, 'tsc'));
    }
    const installedSDK = join(f.directory, 'node_modules', '@upic', 'plugin-sdk');
    const installedPkg = JSON.parse(await readFile(join(installedSDK, 'package.json'), 'utf8'));
    assert.equal(installedPkg.name, '@upic/plugin-sdk');
    assert.equal(installedPkg.private, undefined);
    assert.equal(installedPkg.license, 'Apache-2.0');
    assert.deepEqual(installedPkg.publishConfig, { access: 'public' });
    assert.equal(installedPkg.repository?.url, 'https://github.com/gee1k/uPic.git');
    assert.equal(installedPkg.repository?.directory, 'PluginSDK');
    const sourcePkg = JSON.parse(await readFile(join(sdkRoot, 'package.json'), 'utf8'));
    assert.equal(installedPkg.version, sourcePkg.version);
    assert.equal(installedPkg.bin?.['upic-plugin-update'], './scripts/update-metadata.mjs');
    assert.equal(installedPkg.bin?.['upic-plugin-sign'], undefined);
    for (const binScript of ['scripts/build.mjs', 'scripts/package.mjs', 'scripts/update-metadata.mjs']) {
      assert.ok(((await stat(join(installedSDK, binScript))).mode & 0o111) !== 0, `Installed script is executable: ${binScript}`);
    }
    assert.deepEqual(await readFile(join(installedSDK, 'LICENSE')), await readFile(join(sdkRoot, '..', 'LICENSE')));
    assert.ok(pack.files.some(file => file.path === 'LICENSE'));
    assert.ok(pack.files.some(file => file.path === 'declarations/index.d.mts'));
    for (const path of ['scripts/localization.mjs', 'docs/LOCALIZATION.md', 'docs/OBJECT-DELETE.md', 'template/package.json', 'template/locales/en.json', 'template/locales/zh-Hans.json']) {
      assert.ok(pack.files.some(file => file.path === path), `Localization authoring resource is shipped: ${path}`);
    }
    assert.ok(!pack.files.some(file => /(?:^|\/)(?:CQuickJS|quickjs\.[ch]|tests|OfficialPlugins)(?:\/|$)|^(?:package-lock\.json|tsconfig(?:\.types)?\.json)$/.test(file.path)));
    const exports = Object.keys(await import('../src/index.mjs'));
    const publicTypes = ["import * as SDK from '@upic/plugin-sdk';",
      '/** @type {{ [K in keyof typeof SDK]: 0 extends (1 & typeof SDK[K]) ? never : typeof SDK[K] }} */',
      'const checked = SDK;', ...exports.map(name => `void checked.${name};`),
      "const legacy = { id: 'example.plugin', version: '1.0.0', packageURL: 'https://example.org/file', sha256: 'a'.repeat(64) };",
      "const release = { ...legacy, version: '1.1.0', minHostVersion: '2.1.3' };",
      '/** @type {SDK.UPicPluginUpdateIndex[]} */',
      'const indexes = [legacy, { ...legacy, releases: [release] }, { releases: [release] }]; void indexes;',
      '/** @type {SDK.UPicPluginUpdateIndex} */',
      '// @ts-expect-error A gated release cannot be the legacy root.',
      'const badRoot = release; void badRoot;',
      '/** @type {SDK.UPicPluginUpdateIndex} */',
      '// @ts-expect-error An indexed release must have a minimum host.',
      'const badRelease = { releases: [legacy] }; void badRelease;',
      'void uPic.crypto.pbkdf2SHA256;', 'void uPic.crypto.ecdsaP256Verify;',
      "uPic.crypto.digest('sha256', ''); uPic.crypto.digest('sha256', '', 'base64');",
      "uPic.crypto.hmac('sha256', '', ''); uPic.crypto.hmac('sha256', '', '', 'hex');",
      "uPic.crypto.hmac('sha256', '', '', 'hex', 'hex');",
      '// @ts-expect-error Supplied positional arguments must be strings; omit defaults.',
      "uPic.crypto.digest('sha256', '', undefined);",
      '// @ts-expect-error A later key encoding requires an explicit result encoding.',
      "uPic.crypto.hmac('sha256', '', '', undefined, 'hex');"].join('\n');
    await writeFile(join(f.directory, 'public-api.mjs'), publicTypes);
    run('npx', ['--no-install', 'tsc', '--project', 'tsconfig.json']);
    await writeFile(join(f.directory, 'public-api.mjs'), publicTypes + '\n' + [
      "SDK.hmac({ algorithm: 'sha999', key: 'synthetic', message: '' });",
      'SDK.pbkdf2SHA256({ password: { value: "", encoding: "utf8" }, salt: { value: "", encoding: "hex" }, iterations: "1000" });',
      "SDK.jsonResponse({status: 200, headers: {}, body: '{}'}).url.toLowerCase();",
      "uPic.crypto.ecdsaP256Verify({ publicKeyPEM: '', message: '', signature: '', signatureFormat: 'base64', encoding: 'base64' });",
      'setTimeout(() => {}, 1);',
    ].join('\n'));
    const invalid = spawnSync('npx', ['--no-install', 'tsc', '--project', 'tsconfig.json'],
      { cwd: f.directory, encoding: 'utf8', timeout: 30_000 });
    assert.notEqual(invalid.status, 0);
    for (const diagnostic of [/sha999/, /not assignable to type 'number'/, /type 'unknown'/,
      /UPicECDSASignatureFormat/, /Cannot find name 'setTimeout'/]) {
      assert.match(invalid.stdout + invalid.stderr, diagnostic);
    }
    await writeFile(join(f.directory, 'public-api.mjs'), publicTypes);
    assert.match(run('npx', ['--no-install', 'upic-plugin-build', '--plugin', '.']), /Built 1 portable plugin/);
    assert.match(run('npx', ['--no-install', 'upic-plugin-build', '--plugin', '.', '--check']), /Checked 1 portable plugin/);
    assert.match(run('npx', ['--no-install', 'upic-plugin-package', '--plugin', '.', '--out', './dist']), /Packaged 1 plugin/);
    const archive = await readFile(join(f.directory, 'dist', 'example.custom-upload-0.1.0.upicplugin'));
    assert.equal(readPackage(archive).manifest.id, 'example.custom-upload');
    const realm = vm.createContext({});
    vm.runInContext(await readFile(join(f.directory, 'plugin.js'), 'utf8'), realm);
    const ctx = { config: { endpoint: 'https://upload.example.invalid/upload' }, secrets: { token: 'synthetic' },
      file: { name: 'file.png', mimeType: 'image/png', size: 0, sha256: 'a'.repeat(64), md5: 'b'.repeat(32) },
      nowSeconds: 1, timestamp: '1970-01-01T00:00:01Z', objectKey: 'file.png' };
    const prepared = realm.prepareUpload(ctx);
    assert.equal(prepared.headers.Authorization, 'Bearer synthetic');
    const result = realm.finishUpload({ ...ctx, prepared,
      response: { status: 201, headers: {}, body: '{"url":"https://cdn.example.invalid/file.png"}' } });
    assert.equal(result.url, 'https://cdn.example.invalid/file.png');
    // Verify the template's localization catalogs in the installed tarball consumer.
    // These bins resolve their own installed scripts; no repository module link is available.
    const metadata = JSON.parse(await readFile(join(f.directory, 'manifest.json'), 'utf8'));
    assert.equal(metadata.minHostVersion, '2.1.3');
    assert.deepEqual(metadata.requiredCapabilities, ['metadata.localization']);
    assert.equal(metadata.defaultLocale, 'en');
    assert.deepEqual(readPackage(archive).manifest.localizations, metadata.localizations);
    Object.assign(metadata, { version: '0.1.1', defaultLocale: 'zh-Hans', localizations: { en: 'locales/en.json', 'zh-Hans': 'locales/zh-Hans.json' } });
    await writeFile(join(f.directory, 'manifest.json'), JSON.stringify(metadata));
    await writeFile(join(f.directory, 'public-api.mjs'), publicTypes + '\n/** @type {import("@upic/plugin-sdk").UPicPluginManifest} */\nconst localizedMetadata = '
      + JSON.stringify(metadata) + ';\nvoid localizedMetadata;\n');
    run('npx', ['--no-install', 'tsc', '--project', 'tsconfig.json']);
    assert.match(run('npx', ['--no-install', 'upic-plugin-build', '--plugin', '.']), /Built 1 portable plugin/);
    assert.match(run('npx', ['--no-install', 'upic-plugin-build', '--plugin', '.', '--check']), /Checked 1 portable plugin/);
    assert.match(run('npx', ['--no-install', 'upic-plugin-package', '--plugin', '.', '--out', './dist']), /Packaged 1 plugin/);
    const localizedArchive = await readFile(join(f.directory, 'dist', 'example.custom-upload-0.1.1.upicplugin'));
    assert.deepEqual(readPackage(localizedArchive).manifest.localizations, metadata.localizations);
    // A declaration alone is insufficient: actual catalog text is present in this STORE ZIP.
    for (const [path, text] of [['locales/en.json', 'Example Upload Service'], ['locales/zh-Hans.json', '自定义上传服务示例']]) {
      assert.ok(localizedArchive.includes(Buffer.from(path)));
      assert.ok(localizedArchive.includes(Buffer.from(text)));
    }
    // Verify the third npx bin (upic-plugin-update) end-to-end against a packaged archive.
    assert.match(run('npx', ['--no-install', 'upic-plugin-update', '--help']), /upic-plugin-update/);
    const updatableMetadata = {
      ...metadata,
      version: '0.1.2',
      updateURL: 'https://raw.githubusercontent.com/example/custom-upload/main/update.json',
    };
    await writeFile(join(f.directory, 'manifest.json'), JSON.stringify(updatableMetadata));
    assert.match(run('npx', ['--no-install', 'upic-plugin-build', '--plugin', '.']), /Built 1 portable plugin/);
    assert.match(run('npx', ['--no-install', 'upic-plugin-package', '--plugin', '.', '--out', './dist']), /Packaged 1 plugin/);
    const releasePackage = './dist/example.custom-upload-0.1.2.upicplugin';
    const updateFile = './dist/update.json';
    const githubReleaseURL = 'https://github.com/example/custom-upload/releases/download/v0.1.2/example.custom-upload-0.1.2.upicplugin';
    const genOut = run('npx', ['--no-install', 'upic-plugin-update', 'generate',
      '--package', releasePackage,
      '--package-url', githubReleaseURL,
      '--out', updateFile]);
    assert.match(genOut, /Wrote update metadata/);
    const { releases: [parsedOffer] } = JSON.parse(await readFile(join(f.directory, updateFile), 'utf8'));
    assert.deepEqual(Object.keys(parsedOffer), ['id', 'version', 'packageURL', 'sha256', 'minHostVersion']);
    assert.equal(parsedOffer.minHostVersion, updatableMetadata.minHostVersion);
    assert.equal(parsedOffer.id, 'example.custom-upload');
    assert.equal(parsedOffer.version, '0.1.2');
    assert.equal(parsedOffer.packageURL, githubReleaseURL);
    assert.match(run('npx', ['--no-install', 'upic-plugin-update', 'verify',
      '--metadata', updateFile,
      '--package', releasePackage]), /Verified example\.custom-upload 0\.1\.2 and archive/);
    const overwriteRefused = spawnSync('npx', ['--no-install', 'upic-plugin-update', 'generate',
      '--package', releasePackage, '--package-url', githubReleaseURL, '--out', updateFile],
      { cwd: f.directory, encoding: 'utf8', timeout: 30_000 });
    assert.equal(overwriteRefused.status, 1);
    assert.match(run('npx', ['--no-install', 'upic-plugin-update', 'generate',
      '--package', releasePackage, '--package-url', githubReleaseURL, '--out', updateFile, '--force']), /Wrote update metadata/);
    const wrongPackageVerify = spawnSync('npx', ['--no-install', 'upic-plugin-update', 'verify',
      '--metadata', updateFile, '--package', './dist/example.custom-upload-0.1.1.upicplugin'],
      { cwd: f.directory, encoding: 'utf8', timeout: 30_000 });
    assert.equal(wrongPackageVerify.status, 1);
  } finally { await f.cleanup(); }
});

test('build and package reject native-incompatible optional manifest fields with an actionable path', async () => {
  const f = await fixture();
  try {
    const original = JSON.parse(await readFile(join(f.directory, 'manifest.json'), 'utf8'));
    for (const invalid of [
      { defaultValue: true }, { placeholder: 1 }, { help: {} },
      { options: [{ value: true, label: 'Enabled' }] }, { options: [{ value: 'yes' }] },
      { options: Array.from({ length: 101 }, () => ({ value: 'yes', label: 'Yes' })) },
    ]) {
      const manifest = { ...original, fields: [{ id: 'enabled', label: 'Enabled', type: 'toggle', required: false, ...invalid }], endpointFields: [] };
      await writeFile(join(f.directory, 'manifest.json'), JSON.stringify(manifest));
      for (const command of ['build.mjs', 'package.mjs']) {
        const result = spawnSync(process.execPath, [join(sdkRoot, 'scripts', command), '--plugin', f.directory], { encoding: 'utf8' });
        assert.notEqual(result.status, 0);
        assert.match(result.stderr, /fields\[0\]\.(defaultValue|placeholder|help|options)/);
        if ('defaultValue' in invalid) assert.match(result.stderr, /use "true" or "false"/);
      }
    }
    const valid = { ...original, fields: [...original.fields,
      { id: 'enabled', label: 'Enabled', type: 'toggle', required: false, defaultValue: 'true' },
      { id: 'mode', label: 'Mode', type: 'choice', required: false, options: [{ value: 'safe', label: 'Safe' }] }] };
    await writeFile(join(f.directory, 'manifest.json'), JSON.stringify(valid));
    cli('package.mjs', '--plugin', f.directory, '--out', join(f.root, 'dist'));
    assert.equal(readPackage(await readFile(join(f.root, 'dist', 'example.custom-upload-0.1.0.upicplugin'))).manifest.fields[2].defaultValue, 'true');
  } finally { await f.cleanup(); }
});
