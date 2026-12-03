#!/usr/bin/env node
import { readFile, writeFile, stat, realpath } from 'node:fs/promises';
import { createPrivateKey, createPublicKey, sign, verify } from 'node:crypto';
import { parseArgs } from 'node:util';
import { pathToFileURL } from 'node:url';
import { resolve } from 'node:path';
import { packageLimit, readPackage, secureURL, validateOffer } from './update-format.mjs';

export function rawPublicKey(key) {
  const publicKey = createPublicKey(key);
  if (publicKey.asymmetricKeyType !== 'ed25519') throw new Error('An Ed25519 private key is required');
  return Buffer.from(publicKey.export({ format: 'jwk' }).x, 'base64url').toString('base64');
}
function publicKeyFromRaw(value) {
  const bytes = Buffer.from(value, 'base64');
  if (bytes.length !== 32 || bytes.toString('base64') !== value) throw new Error('Expected a canonical Base64 Ed25519 public key');
  return createPublicKey({ key: { kty: 'OKP', crv: 'Ed25519', x: bytes.toString('base64url') }, format: 'jwk' });
}
export function createSignedUpdate(archive, packageURL, privateKey) {
  if (privateKey.asymmetricKeyType !== 'ed25519') throw new Error('An Ed25519 private key is required');
  const { manifest, sha256 } = readPackage(archive);
  if (manifest.updatePublicKey !== rawPublicKey(privateKey)) throw new Error('Package updatePublicKey does not match the signing key');
  secureURL(manifest.updateURL);
  const offer = validateOffer({ id: manifest.id, version: manifest.version, packageURL: secureURL(packageURL), sha256 });
  const payload = Buffer.from(JSON.stringify(offer), 'utf8');
  return { payload: payload.toString('base64'), signature: sign(null, payload, privateKey).toString('base64') };
}
export function verifySignedUpdate(envelope, publicKeyBase64, archive) {
  if (typeof envelope.payload !== 'string' || typeof envelope.signature !== 'string') throw new Error('Invalid signed envelope');
  const payload = Buffer.from(envelope.payload, 'base64'), signature = Buffer.from(envelope.signature, 'base64');
  if (payload.length > 48 * 1024 || signature.length !== 64 || payload.toString('base64') !== envelope.payload || signature.toString('base64') !== envelope.signature) throw new Error('Invalid signature encoding');
  if (!verify(null, payload, publicKeyFromRaw(publicKeyBase64), signature)) throw new Error('Signature verification failed');
  const offer = validateOffer(JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(payload)));
  if (archive) {
    const { manifest, sha256 } = readPackage(archive);
    if (offer.sha256 !== sha256 || offer.id !== manifest.id || offer.version !== manifest.version) throw new Error('Signed metadata does not match the package');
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
export async function main(args) {
  const { values, positionals } = parseArgs({ args, allowPositionals: true, options: {
    package: { type: 'string' }, 'package-url': { type: 'string' }, 'private-key': { type: 'string' },
    out: { type: 'string' }, metadata: { type: 'string' }, 'public-key': { type: 'string' }, help: { type: 'boolean' }
  } });
  if (values.help || positionals.length === 0) {
    console.log('upic-plugin-sign public-key --private-key KEY.pem\nupic-plugin-sign sign --package PLUGIN.upicplugin --package-url HTTPS_URL --private-key KEY.pem --out UPDATE.json\nupic-plugin-sign verify --metadata UPDATE.json --public-key BASE64 [--package PLUGIN.upicplugin]');
    return;
  }
  if (positionals.length !== 1) throw new Error('Expected one command');
  const command = positionals[0];
  if (command === 'verify') {
    if (!values['public-key']) throw new Error('An explicitly trusted public key is required');
    const envelope = JSON.parse(await boundedRead(values.metadata, 64 * 1024));
    const archive = values.package ? await boundedRead(values.package, packageLimit) : undefined;
    const offer = verifySignedUpdate(envelope, values['public-key'], archive);
    console.log(`Verified ${offer.id} ${offer.version}${archive ? ' and archive' : ''}`);
    return;
  }
  if (!['sign', 'public-key'].includes(command)) throw new Error('Unknown command');
  let key;
  try { key = createPrivateKey(await boundedRead(values['private-key'], 64 * 1024)); }
  catch { throw new Error('Unable to read an unencrypted Ed25519 PKCS#8 private-key file'); }
  if (command === 'public-key') { console.log(rawPublicKey(key)); return; }
  if (!values.out || !values['package-url']) throw new Error('--out and --package-url are required');
  const archive = await boundedRead(values.package, packageLimit);
  const envelope = createSignedUpdate(archive, values['package-url'], key);
  // Never overwrite an existing artifact, package, or key due to a mistaken path.
  await writeFile(values.out, JSON.stringify(envelope, null, 2) + '\n', { flag: 'wx', mode: 0o644 });
  console.log(`Wrote signed metadata: ${values.out}`);
}
// Resolve npm's .bin symlink before comparing with Node's canonical module URL.
// Missing argv paths (for example `node -`) must not break library imports.
const cliEntryPath = process.argv[1] ? await realpath(resolve(process.argv[1])).catch(() => undefined) : undefined;
if (cliEntryPath && import.meta.url === pathToFileURL(cliEntryPath).href) {
  await main(process.argv.slice(2)).catch(error => { console.error(`Update metadata: ${error.message}`); process.exitCode = 1; });
}
