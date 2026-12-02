import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { createHash, createHmac } from 'node:crypto';
import { createServer, request } from 'node:http';
import vm from 'node:vm';

const vector = JSON.parse(await readFile(new URL('./fixtures/s3-put-md5.json', import.meta.url), 'utf8'));
const payload = Buffer.from(vector.bodyHex, 'hex');
async function preparedRequest() {
  const realm = vm.createContext({ uPic: { crypto: {
    digest: (a, text, encoding = 'hex') => createHash(a).update(text, 'utf8').digest(encoding),
    hmac: (a, key, message, encoding = 'hex', keyEncoding = 'utf8') =>
      createHmac(a, Buffer.from(key, keyEncoding)).update(message, 'utf8').digest(encoding),
  } } });
  vm.runInContext(await readFile(new URL('../../OfficialPlugins/s3/plugin.js', import.meta.url), 'utf8'), realm);
  const context = {
    config: { endpoint: vector.endpoint, publicBaseURL: vector.publicBaseURL, region: vector.region },
    secrets: { accessKey: vector.accessKey, secretKey: vector.secretKey, sessionToken: vector.sessionToken },
    file: { name: '照片 +%.png', size: payload.length, mimeType: 'image/png', sha256: vector.sha256, md5: vector.md5 },
    objectKey: vector.objectKey, nowSeconds: vector.nowSeconds, timestamp: '2020-09-13T12:27:40Z',
  };
  return { realm, context, prepared: JSON.parse(JSON.stringify(realm.prepareUpload(context))) };
}

test('S3 signs actual MD5 bytes with an independent Python fixed signature', async () => {
  const { prepared } = await preparedRequest();
  assert.equal(prepared.headers['content-md5'], vector.contentMD5);
  assert.equal(prepared.headers['content-md5'], createHash('md5').update(payload).digest('base64'));
  assert.notEqual(prepared.headers['content-md5'], Buffer.from(vector.md5, 'utf8').toString('base64'));
  assert.match(prepared.headers.authorization, /SignedHeaders=content-md5;content-type;host;x-amz-content-sha256;x-amz-date;x-amz-security-token,/);
  assert.ok(prepared.headers.authorization.endsWith(`Signature=${vector.signature}`));
  assert.equal(prepared.body.kind, 'file');
  assert.equal(prepared.headers['content-type'], 'image/png');
  assert.equal(prepared.url, 'https://bucket.storage.example:9443/bucket/folder/%E7%85%A7%E7%89%87%20%2B%25.png');
});

test('local HTTP checksum oracle rejects missing-header requests and altered bytes', async () => {
  // Only the documented request-integrity requirement is modeled. This is not
  // Amazon S3 and does not verify IAM, retention enforcement, URLSession or TLS.
  const server = createServer(async (incoming, outgoing) => {
    const chunks = [];
    for await (const chunk of incoming) chunks.push(chunk);
    const received = Buffer.concat(chunks);
    const supplied = incoming.headers['content-md5'];
    const matches = supplied === createHash('md5').update(received).digest('base64');
    outgoing.writeHead(matches ? 200 : 400, { 'content-type': 'application/xml' });
    outgoing.end(matches ? '' : `<Error><Code>${supplied ? 'BadDigest' : 'InvalidRequest'}</Code><Message>SYNTHETIC_PROVIDER_DETAIL</Message></Error>`);
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  try {
    const address = server.address();
    assert.ok(address && typeof address !== 'string');
    const { realm, context, prepared } = await preparedRequest();
    const transmit = (headers, bytes) => new Promise((resolve, reject) => {
      const call = request({ hostname: '127.0.0.1', port: address.port,
        method: prepared.method, path: new URL(prepared.url).pathname, headers }, response => {
        const chunks = [];
        response.on('data', chunk => chunks.push(chunk));
        response.on('end', () => resolve({ status: response.statusCode, headers: response.headers,
          body: Buffer.concat(chunks).toString('utf8') }));
      });
      call.on('error', reject); call.end(bytes);
    });
    const missing = { ...prepared.headers }; delete missing['content-md5'];
    const failure = await transmit(missing, payload);
    assert.equal(failure.status, 400);
    assert.throws(() => realm.finishUpload({ ...context, prepared, response: failure }),
      error => /HTTP 400/.test(error.message) && !error.message.includes('SYNTHETIC_PROVIDER_DETAIL'));
    const success = await transmit(prepared.headers, payload);
    assert.equal(success.status, 200);
    assert.equal(realm.finishUpload({ ...context, prepared, response: success }).url,
      'https://cdn.example/images/folder/%E7%85%A7%E7%89%87%20%2B%25.png');
    const altered = Buffer.from(payload); altered[0] ^= 1;
    assert.equal((await transmit(prepared.headers, altered)).status, 400);
  } finally {
    server.closeAllConnections();
    await new Promise((resolve, reject) => server.close(error => error ? reject(error) : resolve()));
  }
});
