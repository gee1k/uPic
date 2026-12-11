/** Author-time validation of optional, plugin-owned native display text. No text is evaluated or formatted. */
import { constants } from 'node:fs';
import { lstat, open, realpath } from 'node:fs/promises';
import { join } from 'node:path';

/** Maximum encoded size of one UTF-8 JSON catalog, shared with the native package reader. */
export const localizationLimit = 256 * 1024;
const utf8 = new TextDecoder('utf-8', { fatal: true });

/**
 * Validate the bounded ASCII locale spelling accepted by native plugin manifests.
 * Language matching is case-insensitive; display catalogs may use language/script/region subtags.
 * @param {unknown} value Locale such as en, en-US or zh-Hans.
 * @returns {boolean} Whether the value is an accepted locale code.
 */
export function isLocaleCode(value) {
  return typeof value === 'string' && value.length <= 63 && !/[^A-Za-z0-9-]/.test(value)
    && /^[A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8})*$/.test(value);
}

/**
 * Validate optional catalog declarations without reading files or granting permissions.
 * The inline manifest is always the default resource, so defaultLocale need not have a catalog.
 * @param {import('../types.js').UPicPluginManifest} manifest Already validated common metadata.
 * @returns {[string, string][]} Locale/path pairs sorted by archive path for deterministic packaging.
 * @throws {Error} For malformed locales, unsafe/duplicate paths, or missing default language.
 */
export function validateLocalizationManifest(manifest) {
  if (manifest.defaultLocale != null && !isLocaleCode(manifest.defaultLocale)) throw new Error('Invalid defaultLocale');
  const declarations = manifest.localizations;
  if (declarations == null) return [];
  if (typeof declarations !== 'object' || Array.isArray(declarations)) throw new Error('localizations must be a locale-to-path object');
  const entries = Object.entries(declarations);
  if (entries.length > 16) throw new Error('localizations supports at most 16 locales');
  if (entries.length && !isLocaleCode(manifest.defaultLocale)) throw new Error('localizations requires a valid defaultLocale');
  const locales = new Set(), paths = new Set();
  for (const [locale, path] of entries) {
    if (!isLocaleCode(locale) || locales.has(locale.toLowerCase())) throw new Error('Invalid or duplicate localization locale');
    if (typeof path !== 'string' || Buffer.byteLength(path) > 240 || /[\x00-\x1f\x7f\\:%]/.test(path)
      || !/^locales\/[A-Za-z0-9][A-Za-z0-9._-]*\.json$/.test(path)
      || paths.has(path.toLowerCase())) throw new Error('Unsafe or duplicate localization path; use distinct locales/*.json files');
    locales.add(locale.toLowerCase()); paths.add(path.toLowerCase());
  }
  return entries.sort((a, b) => a[1] < b[1] ? -1 : a[1] > b[1] ? 1 : 0);
}

/**
 * Enumerate only native display slots from the current manifest. Configuration values,
 * permissions, identities, defaults and runtime hook output are deliberately excluded.
 * @param {import('../types.js').UPicPluginManifest} manifest Validated manifest.
 * @returns {Map<string, {limit: number, nonempty: boolean}>} Stable keys and scalar-count limits.
 */
export function localizationSlots(manifest) {
  const label = { limit: 100, nonempty: true }, longText = { limit: 4000, nonempty: false };
  const placeholder = { limit: 1000, nonempty: false };
  const slots = new Map([['plugin.name', label], ['plugin.description', longText]]);
  const addComposer = (composer, prefix) => {
    for (const part of composer?.parts ?? []) {
      const p = `${prefix}.parts.${part.id}`;
      slots.set(`${p}.label`, label);
      slots.set(`${p}.help`, longText);
      slots.set(`${p}.placeholder`, placeholder);
      for (const option of part.options ?? []) slots.set(`${p}.options.${option.value}.label`, label);
    }
  };
  for (const field of manifest.fields) {
    slots.set(`fields.${field.id}.label`, label);
    slots.set(`fields.${field.id}.help`, longText);
    slots.set(`fields.${field.id}.placeholder`, placeholder);
    for (const option of field.options ?? []) slots.set(`fields.${field.id}.options.${option.value}.label`, label);
  }
  if (manifest.endpointComposer) addComposer(manifest.endpointComposer, 'endpointComposer');
  for (const preset of manifest.presets ?? []) {
    const pp = `presets.${preset.id}`;
    slots.set(`${pp}.name`, label);
    slots.set(`${pp}.subtitle`, { limit: 400, nonempty: false });
    for (const [fieldID, override] of Object.entries(preset.fieldOverrides ?? {})) {
      const fp = `${pp}.fields.${fieldID}`;
      slots.set(`${fp}.label`, label);
      slots.set(`${fp}.help`, longText);
      slots.set(`${fp}.placeholder`, placeholder);
      for (const option of override?.options ?? []) slots.set(`${fp}.options.${option.value}.label`, label);
    }
    if (preset.endpointComposer) addComposer(preset.endpointComposer, `${pp}.endpointComposer`);
  }
  return slots;
}

/**
 * Parse a partial flat UTF-8 JSON catalog and validate all supplied display text.
 * Percent signs, %@, braces and interpolation-looking text stay literal. No formatting occurs.
 * Missing keys fall back to inline manifest text in the host; empty optional help is intentional.
 * @param {Uint8Array} bytes Encoded catalog, at most 256 KiB.
 * @param {import('../types.js').UPicPluginManifest} manifest Validated source manifest.
 * @returns {Record<string, string>} Validated, unmodified text entries.
 * @throws {Error} For invalid UTF-8/JSON, unsupported slots, non-string or oversized text.
 */
export function parseLocalizationCatalog(bytes, manifest) {
  if (!bytes.length || bytes.length > localizationLimit) throw new Error('Localization catalog exceeds the 256 KiB size limit or is empty');
  let catalog;
  try { catalog = JSON.parse(utf8.decode(bytes)); }
  catch { throw new Error('Localization catalog must be valid UTF-8 JSON'); }
  if (!catalog || typeof catalog !== 'object' || Array.isArray(catalog)) throw new Error('Localization catalog must be a flat object');
  const slots = localizationSlots(manifest);
  for (const [key, text] of Object.entries(catalog)) {
    const slot = slots.get(key);
    if (!slot) throw new Error('Localization catalog contains an unknown display slot');
    if (typeof text !== 'string' || !text.isWellFormed() || (slot.nonempty && !text.trim())
      || Array.from(text).length > slot.limit) throw new Error('Localization catalog contains invalid or oversized display text');
  }
  return catalog;
}

/**
 * Load only declared catalogs from a canonical plugin directory. Catalogs and their
 * immediate locales directory must be ordinary files/directories, never symlinks.
 * Read through a non-following descriptor with a bounded buffer and recheck canonical
 * identity before returning bytes, including when files change during authoring.
 * @param {string} directory Plugin source directory.
 * @param {import('../types.js').UPicPluginManifest} manifest Validated manifest.
 * @returns {Promise<[string, Buffer][]>} Validated archive entries, sorted by path.
 * @throws {Error} For missing/unsafe files or invalid catalog text.
 */
export async function readLocalizationFiles(directory, manifest) {
  const declarations = validateLocalizationManifest(manifest);
  if (!declarations.length) return [];
  const root = await realpath(directory), folder = join(root, 'locales');
  const status = await lstat(folder);
  if (!status.isDirectory() || status.isSymbolicLink() || await realpath(folder) !== folder) throw new Error('Localization directory must not be a symlink');
  const entries = [];
  for (const [, path] of declarations) {
    const fullPath = join(root, path), status = await lstat(fullPath);
    if (!status.isFile() || status.isSymbolicLink()) throw new Error('Localization catalog must be a regular file, not a symlink');
    const handle = await open(fullPath, constants.O_RDONLY | (constants.O_NOFOLLOW ?? 0));
    try {
      const descriptor = await handle.stat();
      if (!descriptor.isFile() || descriptor.size > localizationLimit || await realpath(fullPath) !== fullPath) throw new Error('Unsafe or oversized localization catalog');
      const buffer = Buffer.alloc(localizationLimit + 1);
      let length = 0;
      while (length < buffer.length) {
        const { bytesRead } = await handle.read(buffer, length, buffer.length - length, length);
        if (!bytesRead) break;
        length += bytesRead;
      }
      const bytes = buffer.subarray(0, length);
      parseLocalizationCatalog(bytes, manifest);
      if (await realpath(fullPath) !== fullPath) throw new Error('Localization catalog path changed during reading');
      entries.push([path, bytes]);
    } finally { await handle.close(); }
  }
  return entries;
}
