// Optional independent OpenSSL 3 oracle. No user passwords or credentials are read.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
const { vectors } = JSON.parse(readFileSync(new URL('../fixtures/pbkdf2-vectors.json', import.meta.url), 'utf8'));
for (const vector of vectors) {
  const args = ['kdf', '-keylen', String(vector.length), '-kdfopt', 'digest:SHA256',
    '-kdfopt', 'hexpass:' + vector.passwordHex.repeat(vector.passwordRepeat ?? 1),
    '-kdfopt', 'hexsalt:' + vector.saltHex.repeat(vector.saltRepeat ?? 1),
    '-kdfopt', 'iter:' + vector.iterations, '-kdfopt', 'pkcs5:1', 'PBKDF2'];
  const value = execFileSync(process.env.UPIC_TEST_OPENSSL ?? 'openssl', args, { maxBuffer: 1024 * 1024 })
    .toString().trim().replaceAll(':', '').toLowerCase();
  assert.equal(value, vector.derivedHex, vector.name);
}
console.log(`${vectors.length} public PBKDF2 fixtures verified with OpenSSL 3`);
