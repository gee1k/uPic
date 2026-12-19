#!/usr/bin/env node
/** Build and package one source directory or the official collection; never publishes artifacts. */
import { readFile, writeFile, mkdir, realpath, link, rename, unlink } from 'node:fs/promises';
import { createHash, randomUUID } from 'node:crypto';
import { pathToFileURL } from 'node:url';
import { join, resolve } from 'node:path';
import { readPackage, validateManifest } from './update-format.mjs';
import { readLocalizationFiles } from './localization.mjs';
import { buildPlugin, officialDirectories, officialRoot } from './build.mjs';
import { AuthoringError, parseManifestJSON, runCLI } from './diagnostics.mjs';

// Dependency-free ZIP STORE writer. Fixed DOS timestamp 1980-01-01 and sorted entries
// make identical manifest/script bytes produce identical archives on all platforms.
/** @param {Buffer} bytes Archive entry bytes. @returns {number} ZIP CRC-32. */
function crc32(bytes) {
  let crc = 0xffffffff;
  for (const byte of bytes) {
    crc ^= byte;
    for (let bit = 0; bit < 8; bit++) crc = (crc >>> 1) ^ (crc & 1 ? 0xedb88320 : 0);
  }
  return (crc ^ 0xffffffff) >>> 0;
}
/** @param {Array<[string, Buffer]>} files Ordered entry names and bytes. @returns {Buffer} Deterministic ZIP STORE archive. */
function zip(files) {
  const local = [], central = [];
  let offset = 0;
  for (const [name, bytes] of files) {
    const filename = Buffer.from(name, 'utf8'), crc = crc32(bytes);
    const header = Buffer.alloc(30);
    header.writeUInt32LE(0x04034b50); header.writeUInt16LE(20, 4);
    header.writeUInt16LE(0x800, 6); header.writeUInt16LE(33, 12);
    header.writeUInt32LE(crc, 14); header.writeUInt32LE(bytes.length, 18);
    header.writeUInt32LE(bytes.length, 22); header.writeUInt16LE(filename.length, 26);
    const directory = Buffer.alloc(46);
    directory.writeUInt32LE(0x02014b50); directory.writeUInt16LE(20, 4);
    directory.writeUInt16LE(20, 6); directory.writeUInt16LE(0x800, 8);
    directory.writeUInt16LE(33, 14); directory.writeUInt32LE(crc, 16);
    directory.writeUInt32LE(bytes.length, 20); directory.writeUInt32LE(bytes.length, 24);
    directory.writeUInt16LE(filename.length, 28); directory.writeUInt32LE(offset, 42);
    local.push(header, filename, bytes); central.push(directory, filename);
    offset += header.length + filename.length + bytes.length;
  }
  const directory = Buffer.concat(central), end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50); end.writeUInt16LE(files.length, 8);
  end.writeUInt16LE(files.length, 10); end.writeUInt32LE(directory.length, 12);
  end.writeUInt32LE(offset, 16);
  return Buffer.concat([...local, directory, end]);
}
/**
 * Publish complete local ZIP bytes without silently replacing a different release.
 * The temporary file and atomic link/rename share a directory; no partial archive
 * is visible at its final name. Identical bytes are an idempotent no-op.
 * @param {string} destination Final local archive path.
 * @param {Buffer} bytes Deterministic validated ZIP bytes.
 * @param {boolean} overwrite Explicit development-only replacement permission.
 * @returns {Promise<void>}
 * @throws {Error} For different existing bytes unless overwrite is explicit, or filesystem failure.
 */
async function writeArchive(destination, bytes, overwrite) {
  const temporary = `${destination}.${randomUUID()}.tmp`;
  await writeFile(temporary, bytes, { flag: 'wx' });
  try {
    try { await link(temporary, destination); }
    catch (error) {
      if (error.code !== 'EEXIST') throw error;
      if ((await readFile(destination)).equals(bytes)) return;
      if (!overwrite) throw new AuthoringError('Different package bytes already exist for this ID/version; bump manifest.version, or use --overwrite for unpublished development artifacts only. Installed catalogs still reject same-version changes.');
      await rename(temporary, destination);
    }
  } finally { await unlink(temporary).catch(error => { if (error.code !== 'ENOENT') throw error; }); }
}
/**
 * Build current ESM source and write an immutable, deterministic archive with every declared catalog.
 * @param {string} directory Directory containing manifest.json and plugin.mjs.
 * @param {string} destination Output directory, created if necessary.
 * @param {{overwrite?: boolean}} [options] Explicit development-only overwrite; false by default.
 * @returns {Promise<{id: string, name: string, version: string, minHostVersion: string, requiredCapabilities?: string[], file: string, sha256: string}>} Local catalog entry, not a published update metadata file.
 */
export async function packagePlugin(directory, destination, { overwrite = false } = {}) {
  await buildPlugin(directory);
  const manifestBytes = await readFile(join(directory, 'manifest.json'));
  const manifest = parseManifestJSON(manifestBytes.toString('utf8'));
  validateManifest(manifest);
  const scriptBytes = await readFile(join(directory, 'plugin.js'));
  if (manifest.requiredCapabilities?.includes('object.delete')) {
    const scriptText = scriptBytes.toString('utf8');
    if (!scriptText.includes('globalThis.prepareDelete') || !scriptText.includes('globalThis.finishDelete')) {
      throw new AuthoringError('object.delete plugins must expose globalThis.prepareDelete and globalThis.finishDelete in plugin.js', { file: 'plugin.js' });
    }
  }
  const files = [['manifest.json', manifestBytes], ['plugin.js', scriptBytes],
    ...await readLocalizationFiles(directory, manifest)];
  files.sort((a, b) => a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0);
  const archive = zip(files);
  readPackage(archive);
  const filename = `${manifest.id}-${manifest.version}.upicplugin`;
  await mkdir(destination, { recursive: true });
  await writeArchive(join(destination, filename), archive, overwrite);
  const entry = {
    id: manifest.id,
    name: manifest.name,
    version: manifest.version,
    minHostVersion: manifest.minHostVersion,
    ...(manifest.requiredCapabilities?.length ? { requiredCapabilities: manifest.requiredCapabilities } : {}),
    file: filename,
    sha256: createHash('sha256').update(archive).digest('hex'),
  };
  return entry;
}

/**
 * Read single-directory packaging options. Both paths are resolved from the caller's CWD.
 * @param {string[]} arguments_ CLI arguments.
 * @returns {{directory?: string, destination?: string, overwrite?: boolean}} Source/output paths and explicit development overwrite.
 */
function options(arguments_) {
  const result = {};
  while (arguments_.length) {
    const argument = arguments_.shift();
    if (argument === '--overwrite') { result.overwrite = true; continue; }
    if (!['--plugin', '--out'].includes(argument) || !arguments_[0] || arguments_[0].startsWith('--')) {
      throw new AuthoringError('Usage: upic-plugin-package [--plugin DIRECTORY] [--out DIRECTORY] [--overwrite]');
    }
    result[argument === '--plugin' ? 'directory' : 'destination'] = resolve(arguments_.shift());
  }
  return result;
}

// Resolve npm's .bin symlink before comparing with Node's canonical module URL.
const cliEntryPath = process.argv[1] ? await realpath(resolve(process.argv[1])).catch(() => undefined) : undefined;
if (cliEntryPath && import.meta.url === pathToFileURL(cliEntryPath).href) {
  await runCLI('Package', async () => {
    const { directory, destination: requestedDestination, overwrite = false } = options(process.argv.slice(2));
    const directories = directory ? [directory] : await officialDirectories();
    const destination = requestedDestination || join(directory || officialRoot, 'dist');
    const catalog = { schemaVersion: 1, plugins: [] };
    for (const source of directories) catalog.plugins.push(await packagePlugin(source, destination, { overwrite }));
    await writeFile(join(destination, 'catalog.json'), JSON.stringify(catalog, null, 2) + '\n');
    console.log(`Packaged ${catalog.plugins.length} plugin(s) in ${destination} (local, not published)`);
  });
}
