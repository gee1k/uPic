/** @module custom-http/json-path Safe JSON path and template resolver for Custom HTTP responses. */

const FORBIDDEN_KEYS = new Set(['__proto__', 'constructor', 'prototype']);

/**
 * Parse a restricted JSON path (supporting optional leading `$.`, dot keys, array indices `[0]`,
 * and quoted bracket keys `["key-name"]` / `['key-name']`).
 * @param {string} rawPath Path expression.
 * @returns {Array<string | number>} Ordered property/index steps.
 */
export function parseJSONPath(rawPath) {
  let path = rawPath.trim();
  if (!path) throw new Error('Response URL JSON path is empty');
  if (path.startsWith('$.')) path = path.slice(2);
  else if (path.startsWith('$[')) path = path.slice(1);
  else if (path === '$') throw new Error('Response URL JSON path must select a field');

  /** @type {Array<string | number>} */
  const steps = [];
  let index = 0;
  while (index < path.length) {
    const ch = path[index];
    if (ch === '.') {
      if (index === 0 || index === path.length - 1 || path[index + 1] === '.') {
        throw new Error('Invalid JSON path syntax');
      }
      index += 1;
      continue;
    }
    if (ch === '[') {
      index += 1;
      if (index >= path.length) throw new Error('Unterminated bracket in JSON path');
      const quote = path[index];
      if (quote === '"' || quote === "'") {
        index += 1;
        let key = '';
        let closed = false;
        while (index < path.length) {
          const current = path[index];
          if (current === '\\' && index + 1 < path.length) {
            key += path[index + 1];
            index += 2;
            continue;
          }
          if (current === quote) {
            index += 1;
            closed = true;
            break;
          }
          key += current;
          index += 1;
        }
        if (!closed || path[index] !== ']') throw new Error('Invalid quoted key in JSON path');
        if (!key || FORBIDDEN_KEYS.has(key)) throw new Error('Unsafe property in JSON path');
        steps.push(key);
        index += 1;
      } else {
        const close = path.indexOf(']', index);
        if (close < 0) throw new Error('Unterminated array index in JSON path');
        const rawIndex = path.slice(index, close);
        if (!/^(?:0|[1-9]\d{0,6})$/.test(rawIndex)) throw new Error('Invalid array index in JSON path');
        steps.push(Number(rawIndex));
        index = close + 1;
      }
      continue;
    }
    let end = index;
    while (end < path.length && path[end] !== '.' && path[end] !== '[') end += 1;
    const segment = path.slice(index, end);
    if (!segment || FORBIDDEN_KEYS.has(segment)) throw new Error('Unsafe property in JSON path');
    steps.push(segment);
    index = end;
  }
  if (!steps.length) throw new Error('Response URL JSON path is empty');
  return steps;
}

/**
 * Resolve one JSON path against a parsed response object without traversing prototypes.
 * @param {Record<string, unknown> | unknown[]} root Parsed JSON response object or array.
 * @param {string} rawPath Path expression.
 * @returns {string} Non-empty string representation of the resolved primitive value.
 */
export function resolveJSONPath(root, rawPath) {
  const steps = parseJSONPath(rawPath);
  /** @type {unknown} */
  let current = root;
  for (const step of steps) {
    if (typeof step === 'number') {
      if (!Array.isArray(current) || step >= current.length) throw new Error('Configured response URL path did not match');
      current = current[step];
    } else {
      if (current === null || typeof current !== 'object' || Array.isArray(current)) {
        throw new Error('Configured response URL path did not match');
      }
      if (!Object.prototype.hasOwnProperty.call(current, step)) {
        throw new Error('Configured response URL path did not match');
      }
      current = /** @type {Record<string, unknown>} */ (current)[step];
    }
  }
  if (typeof current === 'string' && current.length > 0) return current;
  if (typeof current === 'number' && Number.isFinite(current)) return String(current);
  throw new Error('Configured response URL path did not resolve to a string');
}

/**
 * Render either a direct JSON path (`data.url`) or a URL template with `{{path}}` placeholders.
 * Single-pass replacement guarantees substituted JSON values cannot trigger a second expansion.
 * @param {Record<string, unknown> | unknown[]} root Parsed JSON response object or array.
 * @param {string} template Direct JSON path or `{{path}}` URL template.
 * @returns {string} Rendered candidate URL (caller must still validate via resultURL).
 */
export function renderURLTemplate(root, template) {
  const trimmed = template.trim();
  if (!trimmed) throw new Error('responseURLTemplate is required');
  if (!trimmed.includes('{{')) return resolveJSONPath(root, trimmed);
  let output = '';
  let cursor = 0;
  let replaced = false;
  while (cursor < trimmed.length) {
    const start = trimmed.indexOf('{{', cursor);
    if (start < 0) {
      output += trimmed.slice(cursor);
      break;
    }
    const end = trimmed.indexOf('}}', start + 2);
    if (end < 0) throw new Error('Unterminated placeholder in responseURLTemplate');
    output += trimmed.slice(cursor, start);
    output += resolveJSONPath(root, trimmed.slice(start + 2, end));
    replaced = true;
    cursor = end + 2;
  }
  if (!replaced) throw new Error('Invalid responseURLTemplate');
  return output;
}
