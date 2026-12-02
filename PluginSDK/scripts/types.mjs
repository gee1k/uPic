/** Generate distributable declarations from the checked JSDoc, without executing SDK helpers. */
import { spawnSync } from 'node:child_process';
import { cp, mkdtemp, readFile, readdir, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const output = join(root, 'declarations');
const temporary = await mkdtemp(join(tmpdir(), 'upic-sdk-types-'));
try {
  if (process.argv.slice(2).some(argument => argument !== '--check')) throw new Error('Usage: node scripts/types.mjs [--check]');
  const result = spawnSync(process.execPath, [join(root, 'node_modules/typescript/bin/tsc'),
    '--project', join(root, 'tsconfig.types.json'), '--outDir', temporary], { encoding: 'utf8' });
  if (result.status !== 0) {
    process.stderr.write(result.stdout + result.stderr);
    throw new Error('SDK declaration generation failed');
  }
  if (process.argv.includes('--check')) {
    const generated = (await readdir(temporary)).sort();
    const existing = (await readdir(output).catch(() => [])).sort();
    let matches = JSON.stringify(generated) === JSON.stringify(existing);
    for (const name of generated) {
      if (!matches) break;
      matches = (await readFile(join(temporary, name))).equals(await readFile(join(output, name)));
    }
    if (!matches) throw new Error('SDK declarations are stale; run npm run build:types');
    process.stderr.write('Checked SDK declarations\n');
  } else {
    await rm(output, { recursive: true, force: true });
    await cp(temporary, output, { recursive: true });
    process.stderr.write('Generated SDK declarations\n');
  }
} catch (error) {
  process.stderr.write(`${error instanceof Error ? error.message : 'SDK declaration generation failed'}\n`);
  process.exitCode = 1;
} finally {
  await rm(temporary, { recursive: true, force: true });
}
