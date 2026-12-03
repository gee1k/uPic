import test from 'node:test';
import assert from 'node:assert/strict';
import { cp, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { bundlePlugin, buildPlugin } from '../scripts/build.mjs';
import { packagePlugin } from '../scripts/package.mjs';
import { readPackage, validateManifest } from '../scripts/update-format.mjs';
import { validateRuntimeRequirements } from '../scripts/runtime-requirements.mjs';
import { manifest, packageBytes } from './fixtures/package.mjs';

const template = fileURLToPath(new URL('../template/', import.meta.url));

test('object.delete capability requires protocol 2 and passes manifest/archive validation', () => {
  assert.throws(() => validateRuntimeRequirements({ sdkVersion: 1, requiredCapabilities: ['object.delete'] }), /protocol sdkVersion 2/);
  const valid = manifest({ sdkVersion: 2, requiredCapabilities: ['object.delete'] });
  assert.doesNotThrow(() => validateManifest(valid));
  assert.deepEqual(readPackage(packageBytes(valid)).manifest.requiredCapabilities, ['object.delete']);
});

test('object.delete plugins bundle and validate synchronous prepareDelete and finishDelete hooks', async () => {
  const root = await mkdtemp(join(tmpdir(), 'upic-object-delete-'));
  try {
    await cp(template, root, { recursive: true });
    const { defaultLocale: _d1, localizations: _l1, ...baseManifest } = JSON.parse(await readFile(join(root, 'manifest.json'), 'utf8'));
    const pluginSource = `
      import { deleteJSONResponse, expectStatus, field, jsonResponse, safePath, secret, target } from '@upic/plugin-sdk';
      export function prepareUpload(ctx) {
        return { url: field(ctx, 'endpoint'), method: 'PUT', headers: { Authorization: 'Bearer ' + secret(ctx, 'token') }, body: { kind: 'file' }, idempotent: true };
      }
      export function finishUpload(ctx) {
        const data = jsonResponse(ctx.response, { statuses: [201] });
        return { url: String(data.url), remoteID: ctx.objectKey };
      }
      export function prepareDelete(ctx) {
        const key = safePath(ctx.record.remoteKey || ctx.record.remoteID || '');
        const dest = target(field(ctx, 'endpoint'), key);
        return { method: 'DELETE', url: dest.url, headers: { Authorization: 'Bearer ' + secret(ctx, 'token') } };
      }
      export function finishDelete(ctx) {
        expectStatus(ctx.response, { statuses: [200, 204], label: 'Fixture' });
        if (ctx.response.bodyText) {
          const data = deleteJSONResponse(ctx.response, { statuses: [200], label: 'Fixture' });
          if (data.ok !== true) throw new Error('Fixture delete failed');
        }
        return { deleted: true };
      }
    `;
    await writeFile(join(root, 'plugin.mjs'), pluginSource);
    // Exporting delete hooks without declaring object.delete must fail closed.
    await assert.rejects(bundlePlugin(root), /object\.delete/);

    // Enabling object.delete on protocol 2 succeeds and binds all four globals.
    const deleteManifest = { ...baseManifest, sdkVersion: 2, requiredCapabilities: ['object.delete'] };
    await writeFile(join(root, 'manifest.json'), JSON.stringify(deleteManifest));
    const { code } = await bundlePlugin(root);
    const realm = vm.createContext({});
    vm.runInContext(code, realm, { timeout: 1000 });
    assert.deepEqual(Object.keys(realm).sort(), ['finishDelete', 'finishUpload', 'prepareDelete', 'prepareUpload']);
    const deleteCtx = {
      config: { endpoint: 'https://upload.example.invalid/files' },
      secrets: { token: 'synthetic-token' },
      record: { remoteKey: '2026/a b.png', url: 'https://cdn.example.invalid/2026/a%20b.png', filename: 'a b.png' },
      nowSeconds: 1700000000,
    };
    const prepared = realm.prepareDelete(deleteCtx);
    assert.equal(prepared.method, 'DELETE');
    assert.equal(prepared.url, 'https://upload.example.invalid/files/2026/a%20b.png');
    assert.equal(prepared.headers.Authorization, 'Bearer synthetic-token');
    assert.deepEqual(JSON.parse(JSON.stringify(realm.finishDelete({
      ...deleteCtx, response: { status: 204, headers: {}, bodyText: '' },
    }))), { deleted: true });
    assert.deepEqual(JSON.parse(JSON.stringify(realm.finishDelete({
      ...deleteCtx, response: { status: 200, headers: {}, bodyText: '{"ok":true}' },
    }))), { deleted: true });
    assert.throws(() => realm.finishDelete({
      ...deleteCtx, response: { status: 200, headers: {}, bodyText: '{"ok":false,"secret":"LEAK"}' },
    }), error => /delete failed/.test(error.message) && !error.message.includes('LEAK'));
    assert.throws(() => realm.finishDelete({
      ...deleteCtx, response: { status: 403, headers: {}, bodyText: 'SECRET' },
    }), error => /HTTP 403/.test(error.message) && !error.message.includes('SECRET'));

    const artifact = await packagePlugin(root, join(root, 'dist'));
    await buildPlugin(root, true);
    assert.deepEqual(readPackage(await readFile(join(root, 'dist', artifact.file))).manifest.requiredCapabilities, ['object.delete']);
  } finally { await rm(root, { recursive: true, force: true }); }
});

test('object.delete rejects missing, async, generator, or reassigned delete hook exports', async () => {
  const root = await mkdtemp(join(tmpdir(), 'upic-object-delete-invalid-'));
  try {
    await cp(template, root, { recursive: true });
    const { defaultLocale: _d2, localizations: _l2, ...baseManifest } = JSON.parse(await readFile(join(root, 'manifest.json'), 'utf8'));
    await writeFile(join(root, 'manifest.json'), JSON.stringify({ ...baseManifest, sdkVersion: 2, requiredCapabilities: ['object.delete'] }));
    const uploadHooks = 'export function prepareUpload() { return {}; }\nexport function finishUpload() { return {}; }\n';
    const invalidVariants = [
      uploadHooks,
      uploadHooks + 'export function prepareDelete() { return {}; }\n',
      uploadHooks + 'export async function prepareDelete() { return {}; }\nexport function finishDelete() { return { deleted: true }; }\n',
      uploadHooks + 'export function* prepareDelete() { yield {}; }\nexport function finishDelete() { return { deleted: true }; }\n',
      uploadHooks + 'export function prepareDelete() { return {}; }\nexport async function finishDelete() { return { deleted: true }; }\n',
      uploadHooks + 'export let prepareDelete = () => ({});\nexport function finishDelete() { return { deleted: true }; }\n',
      uploadHooks + 'export function prepareDelete() { return {}; }\nprepareDelete = () => ({});\nexport function finishDelete() { return { deleted: true }; }\n',
    ];
    for (const source of invalidVariants) {
      await writeFile(join(root, 'plugin.mjs'), source);
      await assert.rejects(bundlePlugin(root), /(prepareDelete|finishDelete) (must|binding)/);
    }
  } finally { await rm(root, { recursive: true, force: true }); }
});
