import test from 'node:test';
import assert from 'node:assert/strict';
import { decodeUTF8 } from '../src/index.mjs';

const encodings = ['hex', 'base64', 'base64url'];
const oracle = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });

test('UTF-8 decoder preserves Unicode, NUL, whitespace and BOM using independent strict decoding', () => {
  for (const value of ['', 'ASCII % +', '照片 😀 𝄞', '\0\r\n\t outer ', '\ufeff{"ok":true}', '\ufffd', '\u007f\u0080\u07ff\u0800\uffff\u{10000}\u{10ffff}']) {
    const bytes = Buffer.from(value, 'utf8');
    for (const encoding of encodings) {
      assert.equal(decodeUTF8(bytes.toString(encoding), { encoding }), oracle.decode(bytes));
      assert.equal(decodeUTF8(bytes.toString(encoding), { encoding }), value);
    }
  }
  assert.throws(() => JSON.parse(decodeUTF8('efbbbf7b7d', { encoding: 'hex' })), /JSON|Unexpected/,
    'BOM is not silently removed to make JSON parsing succeed');
});

test('UTF-8 decoder rejects malformed, overlong, surrogate and out-of-range sequences without replacement', () => {
  for (const hex of ['80', 'bf', 'c0af', 'c1bf', 'c2', 'c241', 'e080af', 'e282', 'eda080', 'edbfbf', 'f08080af', 'f4908080', 'f5808080', 'ff', 'e228a1']) {
    const bytes = Buffer.from(hex, 'hex');
    assert.throws(() => oracle.decode(bytes), hex);
    for (const encoding of encodings) assert.throws(() => decodeUTF8(bytes.toString(encoding), { encoding }), /Invalid UTF-8 bytes/, hex);
  }
});

test('UTF-8 decoder enforces encoded prebounds and decoded 32 KiB boundary in all encodings', () => {
  for (const encoding of encodings) {
    const exact = Buffer.from('😀'.repeat(8192));
    assert.equal(decodeUTF8(exact.toString(encoding), { encoding }), oracle.decode(exact));
    assert.throws(() => decodeUTF8(Buffer.concat([exact, Buffer.from('a')]).toString(encoding), { encoding }), /32768/);
    assert.throws(() => decodeUTF8('a'.repeat(65537), { encoding }), /32768/);
  }
  // 32769 Base64 bytes share the permitted 43692-character prebound: decoded bound still applies.
  assert.throws(() => decodeUTF8(Buffer.alloc(32769, 65).toString('base64'), { encoding: 'base64' }), /32768/);
});

test('UTF-8 decoding rejects ambiguous encodings/options and keeps error text free of input', () => {
  for (const options of [undefined, null, [], {}, { encoding: 'utf8' }, { encoding: 'guess' }, { encoding: 'hex', fatal: false }]) {
    assert.throws(() => decodeUTF8('SECRET', options), error => !error.message.includes('SECRET'));
  }
  for (const [value, encoding] of [[42,'hex'], ['abc','hex'], ['ff ','hex'], ['Zh==','base64'], ['Zg','base64'], ['Zh','base64url']]) {
    assert.throws(() => decodeUTF8(value, { encoding }));
  }
  assert.equal(decodeUTF8('Zg==', { encoding: 'base64url' }), 'f');
  assert.equal(decodeUTF8('Zg', { encoding: 'base64url' }), 'f');
});
