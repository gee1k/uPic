#!/usr/bin/env node
/** Deterministic author-time ESM bundling. Installed plugins never need this Node tool. */
import { readFile, writeFile, readdir, realpath } from 'node:fs/promises';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { isAbsolute, join, relative, resolve } from 'node:path';
import { build } from 'esbuild';
import { validateSource } from './source-validation.mjs';
import { validateManifest } from './update-format.mjs';
import { readLocalizationFiles } from './localization.mjs';
import { AuthoringError, bundlerDiagnostic, parseManifestJSON, runCLI } from './diagnostics.mjs';

const sdkRoot = fileURLToPath(new URL('../', import.meta.url));
export const officialRoot = fileURLToPath(new URL('../../OfficialPlugins/', import.meta.url));

/**
 * Check whether a resolved dependency stays inside an allowed source tree.
 * @param {string} root Canonical directory.
 * @param {string} file Canonical dependency path.
 * @returns {boolean} True for the root itself or descendants.
 */
function isWithin(root, file) {
  const path = relative(root, file);
  return path === '' || (!path.startsWith(`..${process.platform === 'win32' ? '\\' : '/'}`) && path !== '..' && !isAbsolute(path));
}

/**
 * Read the repository's independently versioned official plugin directories.
 * @returns {Promise<string[]>} Stable alphabetical directory paths.
 */
export async function officialDirectories() {
  return (await readdir(officialRoot, { withFileTypes: true }))
    .filter(entry => entry.isDirectory() && !['dist', 'releases'].includes(entry.name))
    .map(entry => join(officialRoot, entry.name)).sort();
}

/**
 * Bundle one directory’s plugin.mjs and local modules into synchronous plugin hooks.
 * esbuild resolves modules/tree-shakes; there is no custom text-based module transform.
 * No runtime module loading is permitted, and source dependencies cannot cross plugin boundaries.
 * @param {string} directory Directory containing manifest.json and plugin.mjs.
 * @returns {Promise<{code: string, metafile: import('esbuild').Metafile, manifest: import('../types.js').UPicPluginManifest}>} Deterministic script, auditable dependency graph and manifest.
 * @throws {Error} For unsupported manifests, missing hooks, external/dynamic imports, or build failures.
 */
export async function bundlePlugin(directory) {
  const root = await realpath(directory);
  const entryPath = await realpath(join(root, 'plugin.mjs'));
  const helpers = await realpath(join(sdkRoot, 'src'));
  const manifest = parseManifestJSON(await readFile(join(root, 'manifest.json'), 'utf8'));
  if (!manifest || manifest.entry !== 'plugin.js') throw new AuthoringError('Expected entry plugin.js', { file: 'manifest.json' });
  // New sources declare their host requirement. Archive readers also accept older packages.
  if (manifest.minHostVersion === undefined) throw new AuthoringError('Missing minHostVersion', { file: 'manifest.json' });
  if ('sdkVersion' in manifest) throw new AuthoringError('Remove obsolete sdkVersion', { file: 'manifest.json' });
  try { validateManifest(manifest); }
  catch (error) {
    // This local validator authors fixed messages and numeric field paths. Do
    // not forward parser, filesystem, URL-constructor or unexpected exceptions.
    throw new AuthoringError(error?.constructor === Error ? error.message : 'Invalid manifest structure', { file: 'manifest.json' });
  }
  try { await readLocalizationFiles(root, manifest); }
  catch (error) {
    throw new AuthoringError(error?.constructor === Error && !error.code ? error.message : 'Cannot read declared localization catalogs', { file: 'locales/' });
  }
  const supportsDelete = Boolean(manifest.requiredCapabilities?.includes('object.delete'));
  const entryContents = supportsDelete
    ? "import { prepareUpload, finishUpload, prepareDelete, finishDelete } from './plugin.mjs';\nglobalThis.prepareUpload = prepareUpload;\nglobalThis.finishUpload = finishUpload;\nglobalThis.prepareDelete = prepareDelete;\nglobalThis.finishDelete = finishDelete;"
    : "import { prepareUpload, finishUpload } from './plugin.mjs';\nglobalThis.prepareUpload = prepareUpload;\nglobalThis.finishUpload = finishUpload;";
  const result = await build({
    absWorkingDir: root,
    stdin: { contents: entryContents,
      resolveDir: root, sourcefile: 'abi-entry.mjs', loader: 'js' },
    bundle: true, write: false, platform: 'neutral', format: 'iife', target: 'es2020',
    treeShaking: true, charset: 'ascii', legalComments: 'none', metafile: true, logLevel: 'silent',
    // Removing generated path comments makes equal source bytes reproducible in other directories.
    minifyWhitespace: true, minifyIdentifiers: false, minifySyntax: false,
    banner: { js: '// Generated from plugin.mjs by @upic/plugin-sdk. Do not edit.' },
    plugins: [{ name: 'portable-local-modules', setup(builder) {
      builder.onLoad({ filter: /\.mjs$/ }, async args => {
        const contents = await readFile(args.path, 'utf8');
        validateSource(contents, { path: relative(root, args.path), entry: args.path === entryPath, requireDeleteHooks: supportsDelete });
        return { contents, loader: 'js' };
      });
      builder.onResolve({ filter: /.*/ }, async args => {
        if (['dynamic-import', 'require-call', 'require-resolve'].includes(args.kind)) {
          throw new AuthoringError('Runtime module loading is not supported; use static ESM imports.');
        }
        let candidate;
        if (args.path === '@upic/plugin-sdk') candidate = join(helpers, 'index.mjs');
        else if (args.path.startsWith('./') || args.path.startsWith('../')) candidate = resolve(args.resolveDir, args.path);
        else throw new AuthoringError('Only @upic/plugin-sdk and relative local ESM imports are supported.');
        const path = await realpath(candidate);
        if ((!isWithin(root, path) && !isWithin(helpers, path)) || !path.endsWith('.mjs')) {
          throw new AuthoringError('Imports must be .mjs files inside this plugin or the SDK helpers.');
        }
        return { path };
      });
    } }],
  }).catch(error => { throw bundlerDiagnostic(error); });
  if (result.outputFiles.length !== 1 || Object.values(result.metafile.outputs).some(output => output.imports.length)) {
    throw new AuthoringError('Plugin output must be one fully bundled script');
  }
  return { code: result.outputFiles[0].text, metafile: result.metafile, manifest };
}

/**
 * Generate or compare one installed script without modifying its manifest/version.
 * @param {string} directory Plugin source directory.
 * @param {boolean} [check=false] Compare only; fail when committed output is stale.
 * @returns {Promise<void>}
 */
export async function buildPlugin(directory, check = false) {
  const { code } = await bundlePlugin(directory);
  const destination = join(directory, 'plugin.js');
  if (check) {
    if (await readFile(destination, 'utf8') !== code) throw new AuthoringError('generated plugin.js is stale; run upic-plugin-build --plugin DIRECTORY.', { file: 'plugin.js' });
  } else await writeFile(destination, code);
}

/**
 * Parse the deliberately small CLI argument surface; unknown arguments fail closed.
 * @param {string[]} arguments_ Process arguments after the script name.
 * @returns {{check: boolean, directory?: string}} Build selection.
 */
function options(arguments_) {
  const result = { check: false, directory: undefined };
  while (arguments_.length) {
    const argument = arguments_.shift();
    if (argument === '--check') result.check = true;
    else if (argument === '--plugin' && arguments_[0] && !arguments_[0].startsWith('--')) result.directory = resolve(arguments_.shift());
    else throw new AuthoringError('Usage: upic-plugin-build [--plugin DIRECTORY] [--check]');
  }
  return result;
}

// npm/npx invokes bin symlinks; Node resolves the module URL to its real path.
// Missing argv paths (for example `node -`) must not break library imports.
const cliEntryPath = process.argv[1] ? await realpath(resolve(process.argv[1])).catch(() => undefined) : undefined;
if (cliEntryPath && import.meta.url === pathToFileURL(cliEntryPath).href) {
  await runCLI('Build', async () => {
    const { check, directory } = options(process.argv.slice(2));
    const directories = directory ? [directory] : await officialDirectories();
    for (const path of directories) await buildPlugin(path, check);
    console.log(`${check ? 'Checked' : 'Built'} ${directories.length} portable plugin${directories.length === 1 ? '' : 's'}`);
  });
}
