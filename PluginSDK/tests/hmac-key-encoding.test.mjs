import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { createHmac } from 'node:crypto';
import { convertBytes } from '../src/bytes.mjs';

const fixture = JSON.parse(await readFile(new URL('fixtures/hmac-key-encoding.json', import.meta.url), 'utf8'));

test('shared native HMAC key vectors match independent Node crypto and strict SDK byte decoding', () => {
  for (const vector of fixture.valid) {
    const bytes = Buffer.from(vector.key, 'hex');
    assert.equal(convertBytes(vector.key, { from: 'hex', to: 'base64' }), bytes.toString('base64'));
    for (const encoding of ['hex', 'base64']) {
      assert.equal(createHmac(vector.algorithm, bytes).update(vector.message, 'utf8').digest(encoding), vector[encoding]);
    }
  }
  // Node Buffer's hex parser is intentionally not the validation oracle: it
  // truncates malformed hex. SDK and native host must both reject these inputs.
  for (const key of fixture.invalid) {
    assert.throws(() => convertBytes(key, { from: 'hex', to: 'base64' }), /Invalid hexadecimal bytes/);
  }
});
