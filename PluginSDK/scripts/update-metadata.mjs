#!/usr/bin/env node
import { readFile, writeFile, stat, realpath } from 'node:fs/promises';
import { parseArgs } from 'node:util';
import { pathToFileURL } from 'node:url';
import { resolve } from 'node:path';
import { compareVersion } from './runtime-requirements.mjs';
import { packageLimit, readPackage, secureURL, validateOffer } from './update-format.mjs';

const utf8 = new TextDecoder('utf-8', { fatal: true });

// The root remains a safe, four-field offer for clients that ignore unknown JSON keys.
// A new plugin without a legacy release has no root offer at all.
export function readOffers(index) {
  if (!index || typeof index !== 'object' || Array.isArray(index)) throw new Error('Invalid update metadata');
  if (index.releases !== undefined && (!Array.isArray(index.releases) || index.releases.length === 0)) {
    throw new Error('Invalid releases');
  }
  const offers = [];
  if (!index.releases || ['id', 'version', 'packageURL', 'sha256', 'minHostVersion'].some(k => k in index)) {
    const legacy = validateOffer(index);
    if (legacy.minHostVersion) throw new Error('An offer with minHostVersion belongs in releases');
    offers.push(legacy);
  }
  for (const release of index.releases ?? []) {
    const offer = validateOffer(release);
    if (!offer.minHostVersion) throw new Error('Missing minHostVersion in releases');
    offers.push(offer);
  }
  if (!offers.length || offers.some(o => o.id !== offers[0].id)
      || new Set(offers.map(o => o.version)).size !== offers.length) {
    throw new Error('Empty, mixed or duplicate plugin releases');
  }
  return offers.sort((a, b) => compareVersion(b.version, a.version));
}

export function createUpdateMetadata(archive, packageURL, previous) {
  const { manifest, sha256 } = readPackage(archive);
  if (!manifest.updateURL) throw new Error('Package manifest must declare an HTTPS updateURL');
  secureURL(manifest.updateURL);
  const offer = validateOffer({
    id: manifest.id, version: manifest.version, minHostVersion: manifest.minHostVersion,
    packageURL: secureURL(packageURL), sha256,
  });
  const history = previous === undefined ? [] : readOffers(previous);
  const latest = history[0];
  if (latest && (latest.id !== offer.id || compareVersion(latest.version, offer.version) > 0)) {
    throw new Error('Refusing a plugin ID change or downgrade');
  }
  if (latest?.version === offer.version && JSON.stringify(latest) !== JSON.stringify(offer)) {
    throw new Error('Refusing to replace an immutable plugin release');
  }
  if (!offer.minHostVersion) return offer;
  // Retain only the highest release reachable for each older host range.
  const releases = [offer];
  for (const older of history) {
    if (older.minHostVersion && compareVersion(older.minHostVersion, releases.at(-1).minHostVersion) < 0) {
      releases.push(older);
    }
  }
  const legacy = history.find(o => !o.minHostVersion);
  const index = { ...legacy, releases };
  if (Buffer.byteLength(JSON.stringify(index, null, 2) + '\n') > 64 * 1024) throw new Error('Update metadata exceeds 64 KiB');
  return index;
}

export function verifyUpdateMetadata(metadata, archive) {
  const [offer] = readOffers(metadata);
  if (archive) {
    const { manifest, sha256 } = readPackage(archive);
    if (offer.sha256 !== sha256 || offer.id !== manifest.id || offer.version !== manifest.version
        || offer.minHostVersion !== manifest.minHostVersion) {
      throw new Error('Update metadata does not match the package');
    }
  }
  return offer;
}

async function boundedRead(path, maximum) {
  if (!path) throw new Error('Missing required file argument');
  const info = await stat(path);
  if (!info.isFile() || info.size > maximum) throw new Error('Input file exceeds the size limit');
  const bytes = await readFile(path);
  if (bytes.length > maximum) throw new Error('Input file exceeds the size limit');
  return bytes;
}

function parseMetadataJSON(bytes) {
  try {
    return JSON.parse(utf8.decode(bytes));
  } catch {
    throw new Error('Invalid update metadata JSON');
  }
}

export async function main(args) {
  const { values, positionals } = parseArgs({
    args,
    allowPositionals: true,
    options: {
      package: { type: 'string' },
      'package-url': { type: 'string' },
      previous: { type: 'string' },
      out: { type: 'string' },
      metadata: { type: 'string' },
      force: { type: 'boolean' },
      help: { type: 'boolean' },
    },
  });
  if (values.help || positionals.length === 0) {
    console.log(
      'upic-plugin-update generate --package PLUGIN.upicplugin --package-url HTTPS_URL --out UPDATE.json [--previous OLD.json] [--force]\n' +
      'upic-plugin-update verify --metadata UPDATE.json [--package PLUGIN.upicplugin]'
    );
    return;
  }
  if (positionals.length !== 1) throw new Error('Expected one command');
  const command = positionals[0];
  if (command === 'verify') {
    const metadata = parseMetadataJSON(await boundedRead(values.metadata, 64 * 1024));
    const archive = values.package ? await boundedRead(values.package, packageLimit) : undefined;
    const offer = verifyUpdateMetadata(metadata, archive);
    console.log(`Verified ${offer.id} ${offer.version}${archive ? ' and archive' : ''}`);
    return;
  }
  if (command !== 'generate') throw new Error('Unknown command');
  if (!values.package || !values.out || !values['package-url']) {
    throw new Error('--package, --package-url, and --out are required');
  }
  const archive = await boundedRead(values.package, packageLimit);
  const previous = values.previous ? parseMetadataJSON(await boundedRead(values.previous, 64 * 1024)) : undefined;
  const index = createUpdateMetadata(archive, values['package-url'], previous);
  const offer = verifyUpdateMetadata(index, archive);
  const output = JSON.stringify(index, null, 2) + '\n';
  try {
    await writeFile(values.out, output, { flag: values.force ? 'w' : 'wx', mode: 0o644 });
  } catch (error) {
    if (error?.code === 'EEXIST') throw new Error('Output file already exists; pass --force to overwrite');
    throw error;
  }
  console.log(`Wrote update metadata: ${values.out}`);
}

// Resolve npm's .bin symlink before comparing with Node's canonical module URL.
// Missing argv paths (for example `node -`) must not break library imports.
const cliEntryPath = process.argv[1] ? await realpath(resolve(process.argv[1])).catch(() => undefined) : undefined;
if (cliEntryPath && import.meta.url === pathToFileURL(cliEntryPath).href) {
  await main(process.argv.slice(2)).catch(error => {
    console.error(`Update metadata: ${error.message}`);
    process.exitCode = 1;
  });
}
