import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { resultURL } from '../src/index.mjs';

const vectors = JSON.parse(await readFile(new URL('fixtures/result-urls.json', import.meta.url), 'utf8'));
test('result URL validation agrees with shared native port and UTF-8 byte-count vectors without rewriting query data', () => {
  for (const vector of vectors) {
    const value = vector.url ?? vector.prefix + vector.unit.repeat(vector.count) + (vector.suffix ?? '');
    if (vector.valid) assert.equal(resultURL(value), value, vector.name);
    else assert.throws(() => resultURL(value), undefined, vector.name);
    if (vector.name.includes('at 8192')) assert.equal(Buffer.byteLength(value), 8192, vector.name);
    if (vector.name.includes('above 8192')) assert.ok(Buffer.byteLength(value) > 8192, vector.name);
  }
  assert.throws(() => resultURL('https://example.invalid/\ud800'), /invalid HTTP\(S\) URL/);
});
