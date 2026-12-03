#!/usr/bin/env node
import { readFile, writeFile, stat, realpath } from 'node:fs/promises';
import { parseArgs } from 'node:util';
import { pathToFileURL } from 'node:url';
import { resolve } from 'node:path';
import { packageLimit, readPackage, secureURL, validateOffer } from './update-format.mjs';

const utf8 = new TextDecoder('utf-8', { fatal: true });

export function createUpdateMetadata(archive, packageURL) {
  const { manifest, sha256 } = readPackage(archive);
  if (!manifest.updateURL) throw new Error('Package manifest must declare an HTTPS updateURL');
  secureURL(manifest.updateURL);
  return validateOffer({
    id: manifest.id,
    version: manifest.version,
    packageURL: secureURL(packageURL),
    sha256,
  });
}

export function verifyUpdateMetadata(metadata, archive) {
  const offer = validateOffer(metadata);
  if (archive) {
    const { manifest, sha256 } = readPackage(archive);
    if (offer.sha256 !== sha256 || offer.id !== manifest.id || offer.version !== manifest.version) {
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
      out: { type: 'string' },
      metadata: { type: 'string' },
      force: { type: 'boolean' },
      help: { type: 'boolean' },
    },
  });
  if (values.help || positionals.length === 0) {
    console.log(
      'upic-plugin-update generate --package PLUGIN.upicplugin --package-url HTTPS_URL --out UPDATE.json [--force]\n' +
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
  const offer = createUpdateMetadata(archive, values['package-url']);
  const output = JSON.stringify(offer, null, 2) + '\n';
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
