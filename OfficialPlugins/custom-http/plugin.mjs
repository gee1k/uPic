/** @module custom-http General Custom HTTP API upload plugin supporting multipart, binary, and JSON-Base64 modes. */
import { field, jsonResponse, optionalSecret, resultURL, safePath, text, validateFile } from '@upic/plugin-sdk';
import { renderURLTemplate } from './json-path.mjs';

const BLOCKED_HEADERS = new Set([
  'content-length', 'transfer-encoding', 'connection', 'cookie',
  'proxy-authorization', 'proxy-connection', 'upgrade', 'trailer', 'te',
]);

/**
 * Validate a custom HTTP or HTTPS upload endpoint URL, permitting query parameters while forbidding credentials/fragments.
 * @param {string} rawURL Configured upload endpoint URL.
 * @returns {string} Validated HTTP or HTTPS upload URL.
 */
function validateEndpointURL(rawURL) {
  const value = text(rawURL.trim(), 'endpoint');
  const match = /^https?:\/\/([a-zA-Z0-9.-]+)(?::([0-9]+))?(\/[^?#]*)?(\?[^#]*)?$/i.exec(value);
  if (!match || !match[1] || match[1].includes('..') || /[\s\\]/.test(value) || value.includes('#')) {
    throw new Error('Expected an HTTP or HTTPS upload URL without credentials or a fragment');
  }
  if (match[2] && !(Number(match[2]) >= 1 && Number(match[2]) <= 65535)) throw new Error('Invalid HTTP(S) port');
  const rawPath = match[3] || '';
  if (rawPath) {
    let decoded;
    try { decoded = decodeURIComponent(rawPath); } catch { throw new Error('Invalid URL path encoding'); }
    safePath(decoded);
  }
  let encoded;
  try { encoded = encodeURIComponent(value); } catch { throw new Error('Invalid upload URL'); }
  if (encoded.replace(/%[0-9A-F]{2}/g, 'x').length > 8192) throw new Error('Upload URL exceeds 8192 bytes');
  return value;
}

/**
 * Expand known single-pass request placeholders without allowing substituted values to re-expand.
 * @param {string} template Input string.
 * @param {Record<string, string>} variables Placeholder values.
 * @returns {{value: string, usedAuthorization: boolean}} Expanded text and whether authorization was referenced.
 */
function expandPlaceholders(template, variables) {
  let usedAuthorization = false;
  const value = template.replace(/\{\{(authorization|filename|objectKey|mimeType|sha256|md5)\}\}/g, (_, name) => {
    if (name === 'authorization') usedAuthorization = true;
    return variables[name] ?? '';
  });
  return { value, usedAuthorization };
}

/**
 * Parse an optional JSON object configuration field without reflecting raw content on error.
 * @param {string | undefined} raw Multiline JSON text.
 * @param {string} label Public field label.
 * @returns {Record<string, string | number | boolean>} Validated flat primitive map.
 */
function parseJSONMap(raw, label) {
  const trimmed = typeof raw === 'string' ? raw.trim() : '';
  if (!trimmed) return {};
  let parsed;
  try { parsed = JSON.parse(trimmed); } catch { throw new Error(`${label} must be a valid JSON object`); }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    throw new Error(`${label} must be a valid JSON object`);
  }
  /** @type {Record<string, string | number | boolean>} */
  const entries = {};
  for (const [key, value] of Object.entries(parsed)) {
    if (typeof value !== 'string' && typeof value !== 'number' && typeof value !== 'boolean') {
      throw new Error(`${label} values must be strings, numbers, or booleans`);
    }
    if (typeof value === 'number' && !Number.isFinite(value)) {
      throw new Error(`${label} values must be finite numbers`);
    }
    entries[key] = value;
  }
  return entries;
}

/**
 * Prepare a configurable HTTP upload request (POST/PUT, multipart/binary/json-base64).
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Immutable upload task snapshot.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} Configured request plan.
 * @throws {Error} For invalid endpoint, method, body mode, JSON maps, headers, or field names.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  const url = validateEndpointURL(field(ctx, 'endpoint'));
  const method = field(ctx, 'method', 'POST').toUpperCase();
  if (method !== 'POST' && method !== 'PUT') throw new Error('Custom HTTP method must be POST or PUT');
  const bodyMode = field(ctx, 'bodyMode', 'multipart');
  if (bodyMode !== 'multipart' && bodyMode !== 'binary' && bodyMode !== 'json-base64') {
    throw new Error('Custom HTTP bodyMode must be multipart, binary, or json-base64');
  }
  field(ctx, 'responseURLTemplate');

  const authSecret = optionalSecret(ctx, 'authorization');
  /** @type {Record<string, string>} */
  const variables = {
    authorization: authSecret,
    filename: ctx.file.name,
    objectKey: ctx.objectKey,
    mimeType: ctx.file.mimeType,
    sha256: ctx.file.sha256,
    md5: ctx.file.md5,
  };

  const rawHeaders = parseJSONMap(ctx.config.headersJSON, 'headersJSON');
  /** @type {Record<string, string>} */
  const headers = {};
  const seenHeaders = new Set();
  let usedAuthorization = false;
  for (const [name, rawVal] of Object.entries(rawHeaders)) {
    if (!/^[!#$%&'*+.^_`|~0-9A-Za-z-]+$/.test(name)) throw new Error('Invalid custom header name');
    const lower = name.toLowerCase();
    if (seenHeaders.has(lower)) throw new Error('Duplicate custom header name');
    if (BLOCKED_HEADERS.has(lower)) throw new Error('Disallowed custom header name');
    if (bodyMode === 'multipart' && lower === 'content-type') {
      throw new Error('Content-Type cannot be overridden in multipart mode');
    }
    const expanded = expandPlaceholders(String(rawVal), variables);
    if (expanded.usedAuthorization) usedAuthorization = true;
    headers[name] = text(expanded.value, 'custom header value');
    seenHeaders.add(lower);
  }

  /** @type {import('@upic/plugin-sdk').UPicPreparedUpload['body']} */
  let body;
  if (bodyMode === 'binary') {
    if (!seenHeaders.has('content-type')) headers['Content-Type'] = ctx.file.mimeType;
    body = { kind: 'file' };
  } else {
    const fileField = field(ctx, 'fileField', 'file').trim();
    if (!fileField || fileField.length > 128 || /["\\\u0000-\u001f\u007f]/.test(fileField)) {
      throw new Error('Invalid fileField name');
    }
    const rawFields = parseJSONMap(ctx.config.extraFieldsJSON, 'extraFieldsJSON');
    /** @type {Record<string, string>} */
    const fields = {};
    for (const [key, rawVal] of Object.entries(rawFields)) {
      if (!key || key.length > 128 || /["\\\u0000-\u001f\u007f]/.test(key)) {
        throw new Error('Invalid extra field name');
      }
      if (key === fileField) throw new Error('extraFieldsJSON cannot duplicate fileField');
      const expanded = expandPlaceholders(String(rawVal), variables);
      if (expanded.usedAuthorization) usedAuthorization = true;
      fields[key] = expanded.value;
    }
    if (bodyMode === 'json-base64') {
      if (!seenHeaders.has('content-type')) headers['Content-Type'] = 'application/json';
      body = { kind: 'json-base64', fileField, fields };
    } else {
      body = { kind: 'multipart', fileField, fields };
    }
  }
  if (authSecret && !usedAuthorization && !seenHeaders.has('authorization')) {
    headers.Authorization = authSecret;
    seenHeaders.add('authorization');
  }

  return {
    url,
    method,
    headers,
    body,
    idempotent: method === 'PUT',
  };
}

/**
 * Parse a JSON upload response and extract the public HTTP or HTTPS URL using responseURLTemplate.
 * @param {import('@upic/plugin-sdk').UPicFinishContext} ctx Original task, prepared request, and response.
 * @returns {import('@upic/plugin-sdk').UPicResult} Validated public HTTP or HTTPS URL.
 * @throws {Error} For HTTP/JSON errors, missing path, or unsafe URL; never echoes response bodies.
 */
export function finishUpload(ctx) {
  const data = jsonResponse(ctx.response, { label: 'Custom HTTP' });
  const template = field(ctx, 'responseURLTemplate');
  return { url: resultURL(renderURLTemplate(data, template)) };
}
