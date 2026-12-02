import test from 'node:test';
import assert from 'node:assert/strict';
import { cp, mkdtemp, mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';

const sdkRoot = fileURLToPath(new URL('../', import.meta.url));
const marker = 'SYNTHETIC_SECRET_NEVER_LOG';

/** Use the real CLI in a temporary third-party project; never execute plugin source. */
async function fixture() {
  const root = await mkdtemp(join(tmpdir(), 'upic-cli-diagnostics-'));
  const directory = join(root, 'plugin');
  await cp(join(sdkRoot, 'template'), directory, { recursive: true });
  return { root, directory, cleanup: () => rm(root, { recursive: true, force: true }) };
}

/** Assert process failure without uncaught-error stacks, input values, or source excerpts. */
function failure(script, directory, ...args) {
  const result = spawnSync(process.execPath, [join(sdkRoot, 'scripts', script), '--plugin', directory, ...args], { encoding: 'utf8' });
  assert.equal(result.status, 1);
  assert.equal(result.stdout, '');
  assert.ok(!result.stderr.includes(marker), 'CLI must not echo synthetic secret input');
  assert.doesNotMatch(result.stderr, /\bat JSON\.parse|\bat async |<anonymous_script>|Node\.js v|lineText|abi-entry\.mjs/);
  return result.stderr;
}

test('build/check and package redact malformed manifest contents while retaining JSON locations', async () => {
  const f = await fixture();
  try {
    for (const json of [`{\n"name":"${marker}",broken\n}`, marker, `{"token":"${marker}`]) {
      await writeFile(join(f.directory, 'manifest.json'), json);
      for (const [script, args] of [['build.mjs', ['--check']], ['package.mjs', ['--out', join(f.root, 'out')]]]) {
        const stderr = failure(script, f.directory, ...args);
        assert.match(stderr, /manifest\.json(?::\d+:\d+)?: Invalid JSON; check manifest syntax\./);
        if (json.startsWith('{\n')) assert.match(stderr, /manifest\.json:2:\d+:/);
      }
    }
    await assert.rejects(readFile(join(f.directory, 'plugin.js')), { code: 'ENOENT' });
    await assert.rejects(readFile(join(f.root, 'out', 'catalog.json')), { code: 'ENOENT' });
  } finally { await f.cleanup(); }
});

test('syntax failures identify the actual entry or nested module and exact line/column without source text', async () => {
  const f = await fixture();
  try {
    const original = await readFile(join(f.directory, 'plugin.mjs'), 'utf8');
    const invalidLine = 'export const broken = ;';
    const source = `// First line\nconst token = "${marker}";\n${invalidLine}\n`;
    await mkdir(join(f.directory, 'private'));
    for (const file of ['plugin.mjs', 'private/signing.mjs']) {
      await writeFile(join(f.directory, 'plugin.mjs'), file === 'plugin.mjs' ? source
        : "import { broken } from './private/signing.mjs';\n" + original);
      if (file !== 'plugin.mjs') await writeFile(join(f.directory, file), source);
      for (const script of ['build.mjs', 'package.mjs']) {
        const stderr = failure(script, f.directory);
        assert.ok(stderr.includes(`${file}:3:${invalidLine.indexOf(';') + 1}: Invalid JavaScript syntax`), stderr);
        assert.ok(!stderr.includes(f.root), 'source paths must be relative to the plugin');
        assert.ok(!stderr.includes(invalidLine), 'do not print source lines');
      }
    }
  } finally { await f.cleanup(); }
});

test('unsupported globals and module specifiers retain actionable rules without reflecting input names', async () => {
  const f = await fixture();
  try {
    for (const [source, expected] of [
      [`export function prepareUpload(ctx) { return ${marker}; }\nexport function finishUpload(ctx) { return {}; }`, /plugin\.mjs:1:\d+: Unsupported global/],
      [`import value from '${marker}';\nexport function prepareUpload(ctx) { return value; }\nexport function finishUpload(ctx) { return {}; }`, /Only @upic\/plugin-sdk and relative local ESM imports are supported/],
    ]) {
      await writeFile(join(f.directory, 'plugin.mjs'), source);
      assert.match(failure('build.mjs', f.directory, '--check'), expected);
    }
  } finally { await f.cleanup(); }
});
