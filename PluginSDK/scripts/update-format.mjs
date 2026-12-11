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
  if (!offer || typeof offer !== 'object' || Array.isArray(offer)) throw new Error('Invalid update metadata');
  if (typeof offer.id !== 'string' || !/^[a-z0-9][a-z0-9.-]{1,79}$/.test(offer.id) || offer.id.includes('..') || offer.id.endsWith('.')) throw new Error('Invalid plugin ID');
  if (typeof offer.version !== 'string' || !/^(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})$/.test(offer.version)) throw new Error('Version must be major.minor.patch');
  if (typeof offer.sha256 !== 'string' || !/^[a-f0-9]{64}$/.test(offer.sha256)) throw new Error('Invalid package SHA-256');
  secureURL(offer.packageURL);
  return { id: offer.id, version: offer.version, packageURL: offer.packageURL, sha256: offer.sha256 };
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
      if (field.type === 'text') {
        if (field.options.length && (manifest.sdkVersion !== 2 || !manifest.requiredCapabilities?.includes('config.presets'))) {
          throw new Error(`fields[${index}].options on a text field requires sdkVersion 2 and requiredCapabilities including config.presets`);
        }
        validatePresetOptions(field.options, `fields[${index}].options`);
      }
    }
    ids.add(field.id);
  }
  validateLocalizationManifest(manifest);
  if (new Set(manifest.endpointFields).size !== manifest.endpointFields.length ||
      manifest.endpointFields.some(id => !manifest.fields.some(field => field.id === id && field.type === 'text'))) throw new Error('Invalid endpointFields');
  if (manifest.endpointComposer != null) {
    if (manifest.sdkVersion !== 2 || !manifest.requiredCapabilities?.includes('config.presets')) {
      throw new Error('endpointComposer requires sdkVersion 2 and requiredCapabilities including config.presets');
    }
    validateEndpointComposer(manifest.endpointComposer, manifest, 'endpointComposer');
  }
  if (manifest.presets != null) {
    if (!Array.isArray(manifest.presets)) throw new Error('presets must be an array');
    if (manifest.presets.length && (manifest.sdkVersion !== 2 || !manifest.requiredCapabilities?.includes('config.presets'))) {
      throw new Error('presets requires sdkVersion 2 and requiredCapabilities including config.presets');
    }
    validatePresets(manifest.presets, manifest);
  }
  for (const host of manifest.allowedHosts) {
    if (typeof host !== 'string' || !/^(\*\.)?[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$/.test(host) || host.includes('..') ||
        (host.startsWith('*.') && !host.slice(2).includes('.'))) throw new Error('Invalid allowedHosts');
  }
  if (manifest.updateURL != null) secureURL(manifest.updateURL);
}

function validatePresetOptions(options, path) {
  if (!Array.isArray(options) || options.length > 100) throw new Error(`${path} must be an array of at most 100 options`);
  const seen = new Set();
  for (const [i, option] of options.entries()) {
    if (!option || typeof option.value !== 'string' || !option.value || option.value.length > 200 ||
        typeof option.label !== 'string' || !option.label.trim() || option.label.length > 100 ||
        seen.has(option.value)) {
      throw new Error(`${path}[${i}] requires unique non-empty string value and label`);
    }
    seen.add(option.value);
  }
}

function parseTemplatePlaceholders(template, path) {
  if (typeof template !== 'string' || !template || Buffer.byteLength(template, 'utf8') > 512 ||
      /[\x00-\x20\x7f?#@]/.test(template) || !template.toLowerCase().startsWith('https://')) {
    throw new Error(`${path} must be a bounded HTTPS URL template`);
  }
  const placeholders = [];
  const seen = new Set();
  let i = 0;
  while (i < template.length) {
    const ch = template[i];
    if (ch === '{') {
      const close = template.indexOf('}', i + 1);
      if (close < 0) throw new Error(`${path} has an unclosed placeholder`);
      const name = template.slice(i + 1, close);
      if (!/^[A-Za-z][A-Za-z0-9_]{0,63}$/.test(name)) throw new Error(`${path} has an invalid placeholder name`);
      if (!seen.has(name)) { seen.add(name); placeholders.push(name); }
      i = close + 1;
    } else if (ch === '}') {
      throw new Error(`${path} has an unexpected closing brace`);
    } else {
      i += 1;
    }
  }
  return placeholders;
}

function validateEndpointComposer(composer, manifest, path) {
  if (!composer || typeof composer !== 'object' || Array.isArray(composer)) throw new Error(`${path} must be an object`);
  if (typeof composer.targetField !== 'string' || !manifest.endpointFields.includes(composer.targetField)) {
    throw new Error(`${path}.targetField must reference an endpointFields entry`);
  }
  if (!['appendPath', 'template'].includes(composer.mode)) throw new Error(`${path}.mode must be appendPath or template`);
  const fieldIDs = new Set(manifest.fields.map(f => f.id));
  const parts = composer.parts ?? [];
  if (!Array.isArray(parts) || parts.length > 8) throw new Error(`${path}.parts must be an array of at most 8 parts`);
  const partIDs = new Set();
  for (const [i, part] of parts.entries()) {
    const p = `${path}.parts[${i}]`;
    if (!part || typeof part !== 'object' || typeof part.id !== 'string' || !/^[A-Za-z][A-Za-z0-9_]{0,63}$/.test(part.id) ||
        fieldIDs.has(part.id) || partIDs.has(part.id) ||
        typeof part.label !== 'string' || !part.label.trim() || part.label.length > 100) {
      throw new Error(`${p} has invalid id or label`);
    }
    optionalText(part.placeholder, `${p}.placeholder`);
    optionalText(part.defaultValue, `${p}.defaultValue`);
    optionalText(part.help, `${p}.help`);
    if (part.placeholder != null && part.placeholder.length > 1000) throw new Error(`${p}.placeholder is too long`);
    if (part.help != null && part.help.length > 4000) throw new Error(`${p}.help is too long`);
    if (part.defaultValue != null && part.defaultValue.length > 200) throw new Error(`${p}.defaultValue is too long`);
    if (part.pattern != null && !['bucket', 'region', 'url'].includes(part.pattern)) throw new Error(`${p}.pattern is invalid`);
    if (part.forbidPath != null && (typeof part.forbidPath !== 'boolean' || (part.forbidPath && part.pattern !== 'url'))) {
      throw new Error(`${p}.forbidPath requires pattern="url"`);
    }
    if (part.options != null) validatePresetOptions(part.options, `${p}.options`);
    partIDs.add(part.id);
  }
  if (composer.mode === 'appendPath') {
    if (composer.template != null || (composer.templateRules != null && composer.templateRules.length)) {
      throw new Error(`${path} appendPath mode does not accept template or templateRules`);
    }
    if (parts.length !== 2 || parts[0].pattern !== 'url') {
      throw new Error(`${path} appendPath mode requires exactly 2 parts starting with pattern="url"`);
    }
    return;
  }
  const placeholders = parseTemplatePlaceholders(composer.template, `${path}.template`);
  if (!placeholders.length || placeholders.length > 4) throw new Error(`${path}.template must contain 1..4 placeholders`);
  const textFieldIDs = new Set(manifest.fields.filter(f => f.type === 'text' && f.id !== composer.targetField).map(f => f.id));
  const allowedIDs = new Set([...textFieldIDs, ...partIDs]);
  if (placeholders.some(id => !allowedIDs.has(id)) || [...partIDs].some(id => !placeholders.includes(id))) {
    throw new Error(`${path}.template placeholders must match text fields or declared parts`);
  }
  const rules = composer.templateRules ?? [];
  if (!Array.isArray(rules) || rules.length > 16) throw new Error(`${path}.templateRules must be an array of at most 16 rules`);
  const placeholderSet = new Set(placeholders);
  for (const [i, rule] of rules.entries()) {
    const rp = `${path}.templateRules[${i}]`;
    if (!rule || typeof rule !== 'object' || typeof rule.field !== 'string' || !placeholderSet.has(rule.field)) {
      throw new Error(`${rp}.field must reference a template placeholder`);
    }
    const hasEquals = typeof rule.equals === 'string' && rule.equals.length > 0;
    const hasPrefix = typeof rule.prefix === 'string' && rule.prefix.length > 0;
    if ((rule.equals != null && typeof rule.equals !== 'string') || (rule.prefix != null && typeof rule.prefix !== 'string') ||
        hasEquals === hasPrefix) {
      throw new Error(`${rp} requires exactly one non-empty equals or prefix`);
    }
    const rulePlaceholders = parseTemplatePlaceholders(rule.template, `${rp}.template`);
    if (rulePlaceholders.some(id => !placeholderSet.has(id))) {
      throw new Error(`${rp}.template references unknown placeholders`);
    }
  }
}

function validatePresets(presets, manifest) {
  if (presets.length > 16) throw new Error('presets supports at most 16 variants');
  const fieldsByID = new Map(manifest.fields.map(f => [f.id, f]));
  const seen = new Set();
  for (const [i, preset] of presets.entries()) {
    const p = `presets[${i}]`;
    if (!preset || typeof preset !== 'object' || typeof preset.id !== 'string' || !/^[a-z0-9][a-z0-9-]{0,31}$/.test(preset.id) ||
        seen.has(preset.id) || typeof preset.name !== 'string' || !preset.name.trim() || preset.name.length > 100) {
      throw new Error(`${p} requires a unique id and non-empty name`);
    }
    optionalText(preset.subtitle, `${p}.subtitle`);
    if (preset.subtitle != null && preset.subtitle.length > 400) throw new Error(`${p}.subtitle is too long`);
    if (preset.brand != null && (typeof preset.brand !== 'string' || !/^[a-z0-9-]{1,32}$/.test(preset.brand))) {
      throw new Error(`${p}.brand is invalid`);
    }
    if (preset.matchHostSuffixes != null) {
      if (!Array.isArray(preset.matchHostSuffixes) || preset.matchHostSuffixes.length > 16 ||
          preset.matchHostSuffixes.some(s => typeof s !== 'string' || s !== s.toLowerCase() || !s.startsWith('.') ||
            s.length > 128 || s.includes('..') || !/^[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$/.test(s.slice(1)))) {
        throw new Error(`${p}.matchHostSuffixes is invalid`);
      }
    }
    if (preset.matchHostContains != null) {
      if (!Array.isArray(preset.matchHostContains) || preset.matchHostContains.length > 16 ||
          preset.matchHostContains.some(s => typeof s !== 'string' || !s || s !== s.toLowerCase() ||
            s.length > 64 || !/^[a-z0-9.-]+$/.test(s))) {
        throw new Error(`${p}.matchHostContains is invalid`);
      }
    }
    if (preset.fieldOverrides != null) {
      if (typeof preset.fieldOverrides !== 'object' || Array.isArray(preset.fieldOverrides)) {
        throw new Error(`${p}.fieldOverrides must be an object`);
      }
      for (const [fieldID, override] of Object.entries(preset.fieldOverrides)) {
        const fp = `${p}.fieldOverrides.${fieldID}`;
        const field = fieldsByID.get(fieldID);
        if (!field || !override || typeof override !== 'object' || Array.isArray(override)) {
          throw new Error(`${fp} must reference a declared manifest field`);
        }
        if (override.label != null && (typeof override.label !== 'string' || !override.label.trim() || override.label.length > 100)) {
          throw new Error(`${fp}.label is invalid`);
        }
        optionalText(override.placeholder, `${fp}.placeholder`);
        optionalText(override.help, `${fp}.help`);
        optionalText(override.defaultValue, `${fp}.defaultValue`);
        if (override.placeholder != null && override.placeholder.length > 1000) throw new Error(`${fp}.placeholder is too long`);
        if (override.help != null && override.help.length > 4000) throw new Error(`${fp}.help is too long`);
        if (override.defaultValue != null && override.defaultValue.length > 200) throw new Error(`${fp}.defaultValue is too long`);
        if (override.options != null) {
          if (field.type !== 'text') throw new Error(`${fp}.options is only allowed on text fields`);
          validatePresetOptions(override.options, `${fp}.options`);
        }
        if (override.hiddenWhenDefault != null) {
          if (typeof override.hiddenWhenDefault !== 'boolean') throw new Error(`${fp}.hiddenWhenDefault must be boolean`);
          if (override.hiddenWhenDefault && (field.type === 'secret' || !(override.defaultValue ?? field.defaultValue))) {
            throw new Error(`${fp}.hiddenWhenDefault requires a non-secret field with a defaultValue`);
          }
        }
      }
    }
    if (preset.endpointComposer != null) {
      validateEndpointComposer(preset.endpointComposer, manifest, `${p}.endpointComposer`);
    }
    seen.add(preset.id);
  }
}
function safePath(name) {
  const path = name.endsWith('/') ? name.slice(0, -1) : name;
  if (!path || Buffer.byteLength(path) > 240 || /[\x00-\x1f\x7f\\:%]/.test(path) || path.split('/').some(part => !part || part.startsWith('.'))) throw new Error('Unsafe archive path');
  return path;
}
// Publishing must hash the exact archive and derive identity from its manifest,
// rather than accidentally emitting metadata for a different manifest supplied on the CLI.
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
