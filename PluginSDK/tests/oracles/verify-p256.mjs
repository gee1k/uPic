// Cross-check native signatures using Node/OpenSSL, not the SDK or CryptoKit.
// Input is repository-owned public test material supplied by the Swift test.
import assert from 'node:assert/strict';
import { readFileSync, mkdtempSync, writeFileSync, rmSync } from 'node:fs';
import { verify } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const items = JSON.parse(readFileSync(process.argv[2], 'utf8'));
const temp = mkdtempSync(join(tmpdir(), 'upic-p256-verify-'));
try {
  for (const item of items) {
    const signature = Buffer.from(item.signature, item.encoding);
    const dsaEncoding = item.signatureFormat === 'der' ? 'der' : 'ieee-p1363';
    assert.equal(verify('sha256', Buffer.from(item.message), { key: item.publicKey, dsaEncoding }, signature), true);
    assert.equal(verify('sha256', Buffer.from(item.message + '!'), { key: item.publicKey, dsaEncoding }, signature), false);
    if (item.signatureFormat === 'der') {
      writeFileSync(join(temp, 'public.pem'), item.publicKey);
      writeFileSync(join(temp, 'signature.der'), signature);
      writeFileSync(join(temp, 'message'), item.message);
      execFileSync('openssl', ['dgst', '-sha256', '-verify', join(temp, 'public.pem'),
        '-signature', join(temp, 'signature.der'), join(temp, 'message')], { stdio: 'pipe' });
    }
  }
} finally { rmSync(temp, { recursive: true }); }
console.log(`${items.length} native signatures accepted by Node; DER also accepted by openssl`);
