import { createHash } from 'node:crypto';
import { inflateRawSync } from 'node:zlib';
import { validateRuntimeRequirements } from './runtime-requirements.mjs';
import { validateLocalizationManifest, parseLocalizationCatalog } from './localization.mjs';

export const packageLimit = 16 * 1024 * 1024;
const entryLimit = 2 * 1024 * 1024;
const utf8 = new TextDecoder('utf-8', { fatal: true });
export function secureURL(value) {
  if (typeof value !== 'string' || !value.isWellFormed() || Buffer.byteLength(value, 'utf8') > 8192 || /[\x00-\x20\x7f\\]/.test(value)) throw new Error('Expected a bounded HTTPS URL');
  let url;
  try { url = new URL(value); } catch { throw new Error('Expected an absolute HTTPS URL'); }
  const authority = value.match(/^https:\/\/([^/?#]*)/i)?.[1] ?? '';
  if (url.protocol !== 'https:' || !url.hostname || authority.includes('@') || value.includes('#') || url.username || url.password) throw new Error('HTTPS URL must not contain credentials or a fragment');
  // WHATWG URL accepts port zero. The native update downloader requires 1..65535.
  // Default ports normalize to an empty string; URL already rejects overflow.
  if (url.port && (Number(url.port) < 1 || Number(url.port) > 65535)) throw new Error('HTTPS port must be between 1 and 65535');
  return value;
}
export function validateOffer(offer) {
  if (!offer || typeof offer.id !== 'string' || !/^[a-z0-9][a-z0-9.-]{1,79}$/.test(offer.id) || offer.id.includes('..') || offer.id.endsWith('.')) throw new Error('Invalid plugin ID');
  if (typeof offer.version !== 'string' || !/^(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})$/.test(offer.version)) throw new Error('Version must be major.minor.patch');
  if (typeof offer.sha256 !== 'string' || !/^[a-f0-9]{64}$/.test(offer.sha256)) throw new Error('Invalid package SHA-256');
  secureURL(offer.packageURL);
  return offer;
}
export function crc32(bytes) {
  let crc = 0xffffffff;
  for (const byte of bytes) {
    crc ^= byte;
    for (let bit = 0; bit < 8; bit++) crc = (crc >>> 1) ^ (crc & 1 ? 0xedb88320 : 0);
  }
  return (crc ^ 0xffffffff) >>> 0;
}
/**
 * Check manifest JSON types before producing an archive the native Codable model cannot load.
 * Optional null values follow Swift decodeIfPresent; supplied text/defaults remain strings.
 * @param {unknown} value Optional field value.
 * @param {string} path Public manifest field path, never a supplied value.
 * @returns {void}
 */
function optionalText(value, path) {
  if (value != null && typeof value !== 'string') {
    const hint = path.endsWith('.defaultValue') ? '; toggle defaults use "true" or "false", not booleans' : '';
    throw new Error(`${path} must be a string${hint}`);
  }
}
/**
 * Validate the common build/package manifest contract without executing plugin code.
 * @param {import('../types.js').UPicPluginManifest} manifest Parsed manifest.
 * @returns {void}
 * @throws {Error} For invalid identity, metadata, fields, permissions or protocol requirements.
 */
export function validateManifest(manifest) {
  validateRuntimeRequirements(manifest);
  validateOffer({ id: manifest.id, version: manifest.version, packageURL: 'https://example.invalid/validation', sha256: '0'.repeat(64) });
  if (typeof manifest.name !== 'string' || !manifest.name || manifest.name.length > 100 ||
      typeof manifest.publisher !== 'string' || !manifest.publisher || manifest.publisher.length > 100 ||
      typeof manifest.description !== 'string' || manifest.description.length > 4000 ||
      !Array.isArray(manifest.fields) || manifest.fields.length > 64 ||
      !Array.isArray(manifest.allowedHosts) || manifest.allowedHosts.length > 64 ||
      !Array.isArray(manifest.endpointFields) || manifest.endpointFields.length > 16) throw new Error('Invalid manifest metadata');
  const ids = new Set();
  optionalText(manifest.homepage, 'homepage');
  for (const [index, field] of manifest.fields.entries()) {
    if (!field || typeof field.id !== 'string' || !/^[A-Za-z][A-Za-z0-9_]{0,63}$/.test(field.id) || ids.has(field.id) ||
        typeof field.label !== 'string' || !field.label || field.label.length > 100 ||
        !['text', 'secret', 'choice', 'toggle'].includes(field.type) || typeof field.required !== 'boolean') throw new Error('Invalid manifest field');
    if (field.credentialRole != null &&
        (field.type !== 'secret' || !['identifier', 'secret'].includes(field.credentialRole))) throw new Error('Invalid credentialRole');
    if (field.multiline != null && (typeof field.multiline !== 'boolean' || !['text', 'secret'].includes(field.type))) {
      throw new Error(`fields[${index}].multiline must be a boolean on a text or secret field`);
    }
    if (field.multiline === true && (manifest.sdkVersion !== 2 || !manifest.requiredCapabilities?.includes('config.multiline'))) {
      throw new Error(`fields[${index}].multiline requires sdkVersion 2 and requiredCapabilities including config.multiline`);
    }
    for (const name of ['placeholder', 'defaultValue', 'help']) optionalText(field[name], `fields[${index}].${name}`);
    if (field.options != null) {
      if (!Array.isArray(field.options) || field.options.length > 100) throw new Error(`fields[${index}].options must be an array of at most 100 choices`);
      for (const [optionIndex, option] of field.options.entries()) {
        if (!option || typeof option.value !== 'string' || typeof option.label !== 'string') {
          throw new Error(`fields[${index}].options[${optionIndex}] requires string value and label`);
        }
      }
    }
    ids.add(field.id);
  }
  validateLocalizationManifest(manifest);
  if (new Set(manifest.endpointFields).size !== manifest.endpointFields.length ||
      manifest.endpointFields.some(id => !manifest.fields.some(field => field.id === id && field.type === 'text'))) throw new Error('Invalid endpointFields');
  for (const host of manifest.allowedHosts) {
    if (typeof host !== 'string' || !/^(\*\.)?[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$/.test(host) || host.includes('..') ||
        (host.startsWith('*.') && !host.slice(2).includes('.'))) throw new Error('Invalid allowedHosts');
  }
  if (manifest.updateURL != null) secureURL(manifest.updateURL);
  if (manifest.updatePublicKey != null) {
    if (!manifest.updateURL) throw new Error('updatePublicKey requires an HTTPS updateURL');
    if (typeof manifest.updatePublicKey !== 'string') throw new Error('Invalid updatePublicKey');
    const key = Buffer.from(manifest.updatePublicKey, 'base64');
    if (key.length !== 32 || key.toString('base64') !== manifest.updatePublicKey) throw new Error('Invalid updatePublicKey');
  }
}
function safePath(name) {
  const path = name.endsWith('/') ? name.slice(0, -1) : name;
  if (!path || Buffer.byteLength(path) > 240 || /[\x00-\x1f\x7f\\:%]/.test(path) || path.split('/').some(part => !part || part.startsWith('.'))) throw new Error('Unsafe archive path');
  return path;
}
// Publishing must hash the exact archive and derive identity from its manifest,
// rather than accidentally signing a different manifest supplied on the CLI.
export function readPackage(bytes) {
  if (bytes.length < 22 || bytes.length > packageLimit) throw new Error('Invalid package size');
  let end = -1;
  for (let i = bytes.length - 22; i >= Math.max(0, bytes.length - 65557); i--) {
    if (bytes.readUInt32LE(i) === 0x06054b50 && i + 22 + bytes.readUInt16LE(i + 20) === bytes.length) { end = i; break; }
  }
  if (end < 0) throw new Error('Missing ZIP directory');
  const count = bytes.readUInt16LE(end + 10), centralSize = bytes.readUInt32LE(end + 12), centralOffset = bytes.readUInt32LE(end + 16);
  if (bytes.readUInt16LE(end + 4) || bytes.readUInt16LE(end + 6) || count !== bytes.readUInt16LE(end + 8) || count < 2 || count > 128 || centralOffset + centralSize !== end) throw new Error('Unsupported ZIP directory');
  let cursor = centralOffset, expanded = 0;
  const files = new Map(), paths = new Map(), ranges = [];
  for (let i = 0; i < count; i++) {
    if (cursor + 46 > end || bytes.readUInt32LE(cursor) !== 0x02014b50) throw new Error('Invalid ZIP entry');
    const flags = bytes.readUInt16LE(cursor + 8), method = bytes.readUInt16LE(cursor + 10), crc = bytes.readUInt32LE(cursor + 16);
    const compressed = bytes.readUInt32LE(cursor + 20), size = bytes.readUInt32LE(cursor + 24);
    const nameLength = bytes.readUInt16LE(cursor + 28), extraLength = bytes.readUInt16LE(cursor + 30), commentLength = bytes.readUInt16LE(cursor + 32);
    const next = cursor + 46 + nameLength + extraLength + commentLength;
    if (next > end || flags & ~0x808 || ![0, 8].includes(method) || bytes.readUInt16LE(cursor + 34) || size > entryLimit) throw new Error('Unsupported ZIP entry');
    const nameBytes = bytes.subarray(cursor + 46, cursor + 46 + nameLength), name = utf8.decode(nameBytes), path = safePath(name);
    const folded = path.normalize('NFC').toLowerCase(), directory = name.endsWith('/');
    if (paths.has(folded)) throw new Error('Duplicate archive path');
    paths.set(folded, directory);
    const mode = (bytes.readUInt32LE(cursor + 38) >>> 16) & 0xf000;
    if (mode && mode !== (directory ? 0x4000 : 0x8000)) throw new Error('Links and special files are not supported');
    const offset = bytes.readUInt32LE(cursor + 42);
    if (offset + 30 > centralOffset || bytes.readUInt32LE(offset) !== 0x04034b50) throw new Error('Invalid local ZIP header');
    const localNameLength = bytes.readUInt16LE(offset + 26), start = offset + 30 + localNameLength + bytes.readUInt16LE(offset + 28), stop = start + compressed;
    if (start > centralOffset || stop > centralOffset || bytes.readUInt16LE(offset + 6) !== flags || bytes.readUInt16LE(offset + 8) !== method || !bytes.subarray(offset + 30, offset + 30 + localNameLength).equals(nameBytes)) throw new Error('ZIP headers disagree');
    if (!(flags & 8) && (bytes.readUInt32LE(offset + 14) !== crc || bytes.readUInt32LE(offset + 18) !== compressed || bytes.readUInt32LE(offset + 22) !== size)) throw new Error('ZIP sizes or checksums disagree');
    if (ranges.some(([a, b]) => offset < b && stop > a)) throw new Error('Overlapping ZIP entries');
    ranges.push([offset, stop]);
    expanded += size;
    if (expanded > packageLimit || (directory && (size || compressed))) throw new Error('Expanded package exceeds limits');
    const content = method === 0 ? bytes.subarray(start, stop) : inflateRawSync(bytes.subarray(start, stop), { maxOutputLength: Math.max(1, size) });
    if (content.length !== size || crc32(content) !== crc) throw new Error('ZIP content size or CRC mismatch');
    if (!directory) files.set(path, content);
    cursor = next;
  }
  if (cursor !== end) throw new Error('Invalid ZIP directory length');
  for (const [path] of paths) {
    const parts = path.split('/');
    for (let i = 1; i < parts.length; i++) if (paths.get(parts.slice(0, i).join('/')) === false) throw new Error('File and directory paths conflict');
  }
  const manifestBytes = files.get('manifest.json');
  if (!manifestBytes || manifestBytes.length > 256 * 1024) throw new Error('Missing root manifest.json');
  const manifest = JSON.parse(utf8.decode(manifestBytes));
  validateManifest(manifest);
  for (const [, path] of validateLocalizationManifest(manifest)) {
    const content = files.get(path);
    if (!content) throw new Error('Missing declared localization catalog');
    parseLocalizationCatalog(content, manifest);
  }
  if (typeof manifest.entry !== 'string' || !manifest.entry.endsWith('.js') || !files.get(manifest.entry)?.length) throw new Error('Missing script entry');
  safePath(manifest.entry); utf8.decode(files.get(manifest.entry));
  return { manifest, sha256: createHash('sha256').update(bytes).digest('hex') };
}
