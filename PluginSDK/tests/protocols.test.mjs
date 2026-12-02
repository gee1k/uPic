import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { createHash, createHmac } from 'node:crypto';
import vm from 'node:vm';
import { build } from 'esbuild';
import { fileURLToPath } from 'node:url';

const plugins = ['s3', 'oss', 'cos', 'qiniu', 'see', 'imgur'];
const root = new URL('../../OfficialPlugins/', import.meta.url);
const bridge = {
  digest: (algorithm, text, encoding = 'hex') => createHash(algorithm).update(text, 'utf8').digest(encoding),
  hmac: (algorithm, key, message, encoding = 'hex', keyEncoding = 'utf8') =>
    createHmac(algorithm, Buffer.from(key, keyEncoding)).update(message, 'utf8').digest(encoding),
  base64: text => Buffer.from(text, 'utf8').toString('base64'),
};
async function load(name) {
  const realm = vm.createContext({ uPic: { crypto: bridge } });
  const script = await readFile(new URL(`${name}/plugin.js`, root), 'utf8');
  vm.runInContext(script, realm, { timeout: 1000 });
  return realm;
}
// Vector tests import each plugin's private signing module, never a provider-aware SDK.
async function moduleExports(url) {
  const result = await build({ entryPoints: [fileURLToPath(url)], bundle: true, write: false,
    platform: 'neutral', format: 'iife', globalName: 'testModule', target: 'es2020',
    alias: { '@upic/plugin-sdk': fileURLToPath(new URL('../src/index.mjs', import.meta.url)) } });
  const realm = vm.createContext({ uPic: { crypto: bridge } });
  vm.runInContext(result.outputFiles[0].text, realm);
  return realm.testModule;
}
const sdk = await moduleExports(new URL('../src/index.mjs', import.meta.url));
const s3Signing = await moduleExports(new URL('s3/signing.mjs', root));
const ossSigning = await moduleExports(new URL('oss/signing.mjs', root));
const cosSigning = await moduleExports(new URL('cos/signing.mjs', root));
const qiniuSigning = await moduleExports(new URL('qiniu/signing.mjs', root));
const plain = object => JSON.parse(JSON.stringify(object));
function context(extra = {}) {
  return {
    config: { endpoint: 'https://bucket.storage.example', publicBaseURL: 'https://cdn.example/images', region: 'us-east-1', bucket: 'examplebucket' },
    secrets: { accessKey: 'test-access', secretKey: 'test-secret', apiKey: 'test-see', clientID: 'test-client' },
    file: { name: '照片 +%.png', mimeType: 'image/png', size: 3,
      sha256: 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad', md5: '900150983cd24fb0d6963f7d28e17f72' },
    objectKey: 'folder/照片 +%.png', timestamp: '2020-09-13T12:27:40Z', nowSeconds: 1600000060,
    ...extra,
  };
}
function response(body, status = 200) { return { status, headers: {}, body: typeof body === 'string' ? body : JSON.stringify(body) }; }

// Public AWS documentation credentials and expected signatures; no real credentials.
// https://docs.aws.amazon.com/AmazonS3/latest/developerguide/sig-v4-header-based-auth.html
const aws = { accessKey: 'AKIAIOSFODNN7EXAMPLE', secretKey: 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY',
  region: 'us-east-1', timestamp: '20130524T000000Z' };
test('S3 official GET Object signature vector', () => {
  const hash = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
  const actual = s3Signing.signRequest({ ...aws, method: 'GET', path: '/test.txt', payloadHash: hash,
    headers: { host: 'examplebucket.s3.amazonaws.com', range: 'bytes=0-9', 'x-amz-content-sha256': hash, 'x-amz-date': aws.timestamp } });
  assert.equal(actual.signature, 'f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41');
  assert.equal(bridge.digest('sha256', actual.canonical), '7344ae5b7ee6c3e7e6b0fe0640412a37625d1fbfff95c48bbb2dc43964946972');
});
test('S3 official PUT Object signature includes escaped dollar and storage-class', () => {
  const hash = '44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072';
  const actual = s3Signing.signRequest({ ...aws, method: 'PUT', path: sdk.encodePath('/test$file.text'), payloadHash: hash,
    headers: { host: 'examplebucket.s3.amazonaws.com', date: 'Fri, 24 May 2013 00:00:00 GMT',
      'x-amz-content-sha256': hash, 'x-amz-date': aws.timestamp, 'x-amz-storage-class': 'REDUCED_REDUNDANCY' } });
  assert.equal(actual.signature, '98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd');
});
test('OSS official canonical hash and independently calculated complete V4 signature', () => {
  // https://help.aliyun.com/en/oss/developer-reference/recommend-to-use-signature-version-4
  const actual = ossSigning.signRequest({ method: 'PUT', path: '/examplebucket/exampleobject', timestamp: '20250411T064124Z',
    region: 'cn-hangzhou', accessKey: 'EXAMPLE', secretKey: 'yourAccessKeySecret',
    additionalHeaders: ['content-length', 'content-disposition'], headers: {
      'content-disposition': 'attachment', 'content-length': '3', 'content-md5': 'ICy5YqxZB1uWSwcVLSNLcA==',
      'content-type': 'text/plain', 'x-oss-content-sha256': 'UNSIGNED-PAYLOAD', 'x-oss-date': '20250411T064124Z' } });
  assert.equal(bridge.digest('sha256', actual.canonical), 'c46d96390bdbc2d739ac9363293ae9d710b14e48081fcb22cd8ad54b63136eca');
  // The docs' sample signing key does not derive from their literal "yourAccessKeySecret".
  // Python hmac/hashlib independently produces this signature using that stated secret;
  // the key derivation also matches both official Python and Swift SDK implementations.
  // See tests/reference-vectors.py and docs/PROTOCOLS.md for the discrepancy.
  assert.equal(actual.signature, 'd3694c2dfc5371ee6acd35e88c4871ac95a7ba01d3a2f476768fe61218590097');
  assert.equal(bridge.hmac('sha256', '3543b7686e65eda71e5e5ca19d548d78423c37e8ddba4dc9d83f90228b457c76', actual.stringToSign, 'hex', 'hex'),
    '053edbf550ebd239b32a9cdfd93b0b2b3f2d223083aa61f75e9ac16856d61f23');
});
test('COS official Unicode URI canonical-request hash vector', () => {
  // COS masks the secret and final signature in its docs; the canonical SHA-1 is public.
  // https://cloud.tencent.com/document/product/436/7778
  const actual = cosSigning.canonicalRequest({ method: 'PUT', rawPath: '/exampleobject(腾讯云)', headers: {
    'content-length': '13', 'content-md5': 'mQ/fVh815F3k6TAUm8m0eg==', 'content-type': 'text/plain',
    date: 'Thu, 16 May 2019 06:45:51 GMT', host: 'examplebucket-1250000000.cos.ap-beijing.myqcloud.com',
    'x-cos-acl': 'private', 'x-cos-grant-read': 'uin="100000000011"' } });
  assert.equal(bridge.digest('sha1', actual.text), '8b2751e77f43a0995d6e9eb9477f4b685cca4172');
});
test('COS HMAC uses ASCII hex intermediate key (independent Python hashlib fixture)', () => {
  const actual = cosSigning.signRequest({ method: 'PUT', rawPath: '/照片/my image+%.png', accessKey: 'test-access', secretKey: 'test-secret',
    keyTime: '1600000000;1600000960', headers: { host: 'examplebucket-1250000000.cos.ap-beijing.myqcloud.com',
      'content-type': 'image/png', 'content-md5': 'kAFQmDzST7DWlj99KOF/cg==', 'x-cos-security-token': 'test/session+token=' } });
  assert.equal(actual.signature, '91c1f431f2907351fde085a79fea17b564b2f1c7');
});
test('Qiniu official complete upload-token vector (preserves Base64 padding)', () => {
  // https://developer.qiniu.com/kodo/manual/upload-token
  const policy = { scope: 'my-bucket:sunflower.jpg', deadline: 1451491200,
    returnBody: '{"name":$(fname),"size":$(fsize),"w":$(imageInfo.width),"h":$(imageInfo.height),"hash":$(etag)}' };
  const expected = 'MY_ACCESS_KEY:wQ4ofysef1R7IKnrziqtomqyDvI=:eyJzY29wZSI6Im15LWJ1Y2tldDpzdW5mbG93ZXIuanBnIiwiZGVhZGxpbmUiOjE0NTE0OTEyMDAsInJldHVybkJvZHkiOiJ7XCJuYW1lXCI6JChmbmFtZSksXCJzaXplXCI6JChmc2l6ZSksXCJ3XCI6JChpbWFnZUluZm8ud2lkdGgpLFwiaFwiOiQoaW1hZ2VJbmZvLmhlaWdodCksXCJoYXNoXCI6JChldGFnKX0ifQ==';
  assert.equal(qiniuSigning.uploadToken('MY_ACCESS_KEY', 'MY_SECRET_KEY', policy), expected);
});
test('raw digest bytes convert to Base64 without UTF-8 conversion', () => {
  assert.equal(sdk.hexBase64('900150983cd24fb0d6963f7d28e17f72'), 'kAFQmDzST7DWlj99KOF/cg==');
  for (const hex of ['', 'ff', 'ffee', 'ffeedd', 'ffeeddcc']) assert.equal(sdk.hexBase64(hex), Buffer.from(hex, 'hex').toString('base64'));
  assert.throws(() => sdk.hexBase64('zz'), /Invalid hexadecimal/);
});
test('URL encoding preserves slashes, percent literals, Unicode and repeated separators', () => {
  assert.equal(sdk.target('https://EXAMPLE.com:443/bucket', 'folder//照片 +%?#.png').url,
    'https://example.com/bucket/folder//%E7%85%A7%E7%89%87%20%2B%25%3F%23.png');
  assert.equal(sdk.target('https://example.com:9443/bucket', 'a.png').host, 'example.com:9443');
  assert.equal(sdk.target('https://example.com/bucket', '图片 文件/重命名 +%2F%5C%25?#.png').url,
    'https://example.com/bucket/%E5%9B%BE%E7%89%87%20%E6%96%87%E4%BB%B6/%E9%87%8D%E5%91%BD%E5%90%8D%20%2B%252F%255C%2525%3F%23.png');
  for (const base of ['http://example.com', 'https://user@example.com', 'https://example.com?x=1', 'https://example.com/#x',
    'https://example.com/../x', 'https://example.com/%2E%2e/x', 'https://example.com:99999', 'https://example.com/\r\nx']) {
    assert.throws(() => sdk.target(base, 'a.png'));
  }
  assert.throws(() => sdk.target('https://example.com', 'a/../b'), /Dot path/);
});

for (const name of plugins) {
  test(`${name}: manifest matches ABI and standalone script runs without Node or browser globals`, async () => {
    const manifest = JSON.parse(await readFile(new URL(`${name}/manifest.json`, root), 'utf8'));
    for (const key of ['id', 'name', 'version', 'sdkVersion', 'publisher', 'description', 'entry', 'allowedHosts', 'endpointFields', 'fields']) assert.ok(Object.hasOwn(manifest, key), key);
    const controlsKey = ['s3', 'oss', 'cos', 'qiniu'].includes(name);
    assert.equal(manifest.sdkVersion, 2);
    assert.equal(manifest.fileSaveCapability, controlsKey ? 'objectKey' : undefined);
    assert.deepEqual(manifest.requiredCapabilities, controlsKey ? ['upload.naming', 'metadata.localization'] : ['metadata.localization']);
    assert.equal(manifest.entry, 'plugin.js');
    assert.match(manifest.version, /^\d+\.\d+\.\d+$/);
    assert.equal(new Set(manifest.fields.map(field => field.id)).size, manifest.fields.length);
    for (const field of manifest.fields) {
      assert.equal(typeof field.required, 'boolean');
      if (field.type === 'secret') {
        assert.equal(field.credentialRole, ['accessKey', 'clientID'].includes(field.id) ? 'identifier' : 'secret');
      }
    }
    for (const field of manifest.endpointFields) assert.equal(manifest.fields.find(item => item.id === field)?.type, 'text');
    const realm = await load(name);
    for (const global of ['process', 'require', 'Buffer', 'fetch', 'URL', 'setTimeout', 'UPicSDK', 'testModule']) assert.equal(vm.runInContext(`typeof ${global}`, realm), 'undefined');
    const ctx = context();
    const prepared = plain(realm.prepareUpload(ctx));
    assert.equal(typeof prepared.idempotent, 'boolean');
    assert.equal(typeof prepared.headers, 'object');
    assert.equal(typeof prepared.then, 'undefined');
    const hostname = new URL(prepared.url).hostname;
    const allowed = manifest.allowedHosts.includes(hostname) || manifest.endpointFields.some(field => ctx.config[field] && new URL(ctx.config[field]).hostname === hostname);
    assert.equal(allowed, true, 'request destination is permitted by the manifest');
    assert.throws(() => realm.finishUpload({ ...ctx, prepared, response: response('secret echoed by provider', 403) }), /HTTP 403/);
  });
}
test('S3 includes bucket path, session token and exact file hash, without an ACL change', async () => {
  const plugin = await load('s3'), ctx = context();
  ctx.config.endpoint = 'https://account.r2.cloudflarestorage.com/photos';
  ctx.config.region = 'auto'; ctx.secrets.sessionToken = 'temporary';
  const prepared = plugin.prepareUpload(ctx);
  assert.equal(prepared.url, 'https://account.r2.cloudflarestorage.com/photos/folder/%E7%85%A7%E7%89%87%20%2B%25.png');
  assert.equal(prepared.headers['x-amz-content-sha256'], ctx.file.sha256);
  assert.match(prepared.headers.authorization, /\/auto\/s3\/aws4_request/);
  assert.match(prepared.headers.authorization, /x-amz-security-token/);
  assert.equal(prepared.headers['x-amz-acl'], undefined);
  assert.equal(prepared.expiresAt, ctx.nowSeconds + 900);
});
test('OSS requires the bucket in canonical URI and signs its security token', async () => {
  const plugin = await load('oss'), ctx = context(); ctx.config.region = 'cn-hangzhou'; ctx.secrets.sessionToken = 'temporary';
  const prepared = plugin.prepareUpload(ctx);
  assert.equal(prepared.headers['content-md5'], 'kAFQmDzST7DWlj99KOF/cg==');
  assert.equal(prepared.headers['x-oss-security-token'], 'temporary');
  assert.equal(prepared.headers['x-oss-content-sha256'], 'UNSIGNED-PAYLOAD');
  const changed = structuredClone(ctx); changed.config.bucket = 'another-bucket';
  assert.notEqual(plugin.prepareUpload(changed).headers.authorization, prepared.headers.authorization);
});
test('COS wire URI is encoded but signing path retains the object Unicode text', async () => {
  const plugin = await load('cos'), ctx = context();
  const prepared = plugin.prepareUpload(ctx);
  assert.match(prepared.url, /%E7%85%A7%E7%89%87/);
  assert.match(prepared.headers.authorization, /q-sign-time=1600000000;1600000960/);
  assert.match(prepared.headers.authorization, /q-header-list=content-md5;content-type;host/);
});
for (const name of ['s3', 'oss', 'cos']) {
  test(`${name}: success yields public key URL; XML error inside HTTP 200 is rejected`, async () => {
    const plugin = await load(name), ctx = context(), prepared = plugin.prepareUpload(ctx);
    assert.deepEqual(plain(plugin.finishUpload({ ...ctx, prepared, response: response('') })), {
      url: 'https://cdn.example/images/folder/%E7%85%A7%E7%89%87%20%2B%25.png', remoteID: ctx.objectKey });
    assert.throws(() => plugin.finishUpload({ ...ctx, prepared, response: response('<Error><Code>AccessDenied</Code></Error>') }), /upload error/);
  });
}
test('Qiniu scopes token to UTF-8 key and validates returned key/hash', async () => {
  const plugin = await load('qiniu'), ctx = context(), prepared = plugin.prepareUpload(ctx);
  const policy = JSON.parse(Buffer.from(prepared.body.fields.token.split(':')[2], 'base64url').toString('utf8'));
  assert.deepEqual(policy, { scope: 'examplebucket:' + ctx.objectKey, deadline: ctx.nowSeconds + 3600 });
  assert.equal(prepared.body.fileField, 'file');
  assert.equal(prepared.body.fields.key, ctx.objectKey);
  assert.equal(plugin.finishUpload({ ...ctx, prepared, response: response({ key: ctx.objectKey, hash: 'qiniu-etag' }) }).remoteID, ctx.objectKey);
  assert.throws(() => plugin.finishUpload({ ...ctx, prepared, response: response({ key: 'other.png', hash: 'qiniu-etag' }) }), /expected object/);
});
test('S.EE uses documented raw API key and returns data.url instead of share page', async () => {
  const plugin = await load('see'), ctx = context(), prepared = plugin.prepareUpload(ctx);
  assert.equal(prepared.headers.Authorization, 'test-see');
  assert.equal(prepared.body.fields.is_private, '0');
  assert.equal(prepared.idempotent, false);
  assert.deepEqual(plain(plugin.finishUpload({ ...ctx, prepared, response: response({ code: 0, data: { url: 'https://cdn.example/a.png', page: 'https://s.ee/share', file_id: 42 } }) })),
    { url: 'https://cdn.example/a.png', remoteID: '42' });
  assert.throws(() => plugin.finishUpload({ ...ctx, prepared, response: response({ code: 1, data: { url: 'https://cdn.example/a.png' } }) }), /did not confirm/);
  for (const fileID of ['', {}, [], false, Number.MAX_SAFE_INTEGER + 1]) {
    assert.throws(() => plugin.finishUpload({ ...ctx, prepared,
      response: response({ code: 0, data: { url: 'https://cdn.example/a.png', file_id: fileID } }) }), /invalid file ID/);
  }
  assert.equal(plugin.finishUpload({ ...ctx, prepared,
    response: response({ code: 0, data: { url: 'https://cdn.example/a.png', file_id: 'file-42' } }) }).remoteID, 'file-42');
  assert.equal(plugin.finishUpload({ ...ctx, prepared,
    response: response({ code: 0, data: { url: 'https://cdn.example/a.png' } }) }).remoteID, undefined);
});
test('Imgur Client-ID and Bearer use separate secrets, no refresh/client-secret assumption', async () => {
  const plugin = await load('imgur'), ctx = context();
  assert.equal(plugin.prepareUpload(ctx).headers.Authorization, 'Client-ID test-client');
  ctx.config.authMode = 'accessToken';
  assert.throws(() => plugin.prepareUpload(ctx), /accessToken is required/);
  ctx.secrets.accessToken = 'test-token';
  const prepared = plugin.prepareUpload(ctx);
  assert.equal(prepared.headers.Authorization, 'Bearer test-token');
  assert.equal(prepared.body.fileField, 'image');
  assert.equal(prepared.headers['content-type'], undefined, 'host owns multipart boundary');
  assert.equal(prepared.idempotent, false);
  assert.deepEqual(plain(plugin.finishUpload({ ...ctx, prepared, response: response({ success: true, data: { id: 'abc', link: 'https://i.imgur.com/abc.png', deletehash: 'sensitive-delete-key' } }) })),
    { url: 'https://i.imgur.com/abc.png', remoteID: 'abc' });
  ctx.file.mimeType = 'application/pdf';
  assert.throws(() => plugin.prepareUpload(ctx), /images only/);
});
test('response failures never expose provider bodies or arbitrary error messages', async () => {
  for (const name of ['qiniu', 'see', 'imgur']) {
    const plugin = await load(name), ctx = context(), prepared = plugin.prepareUpload(ctx);
    for (const body of ['SECRET echoed from provider', 'null', '[]', '{}']) {
      assert.throws(() => plugin.finishUpload({ ...ctx, prepared, response: response(body) }), error => !error.message.includes('SECRET'));
    }
  }
});
test('invalid file digest, control characters and unsafe result URLs fail closed', async () => {
  const plugin = await load('s3');
  const badDigest = context(); badDigest.file.sha256 = 'not-a-hash';
  assert.throws(() => plugin.prepareUpload(badDigest), /SHA-256/);
  const badHeader = context(); badHeader.secrets.sessionToken = 'bad\r\nInjected: yes';
  assert.throws(() => plugin.prepareUpload(badHeader), /control characters/);
  for (const value of ['javascript:alert(1)', 'https://user@cdn.example/a', 'http://cdn.example/a', 'https://cdn.example/a\nb']) assert.throws(() => sdk.resultURL(value));
});

test('documented crypto options preserve RFC 4231 HMAC bytes and explicit key encoding', () => {
  const key = '0b'.repeat(20);
  assert.equal(sdk.hmac({ algorithm: 'sha256', key, keyEncoding: 'hex', message: 'Hi There' }),
    'b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7');
  assert.notEqual(sdk.hmac({ algorithm: 'sha256', key, message: 'Hi There' }),
    sdk.hmac({ algorithm: 'sha256', key, keyEncoding: 'hex', message: 'Hi There' }));
  assert.equal(sdk.digest('sha256', 'abc'), context().file.sha256);
  assert.equal(sdk.base64('照片'), Buffer.from('照片', 'utf8').toString('base64'));
});

test('provider-private canonicalizers reject case-insensitive duplicate headers', () => {
  const duplicate = { host: 'one.example', Host: 'two.example' };
  assert.throws(() => s3Signing.signRequest({ ...aws, method: 'PUT', path: '/a', payloadHash: '0'.repeat(64), headers: duplicate }), /Duplicate header/);
  assert.throws(() => ossSigning.signRequest({ ...aws, method: 'PUT', path: '/bucket/a', headers: duplicate }), /Duplicate header/);
  assert.throws(() => cosSigning.canonicalRequest({ method: 'PUT', rawPath: '/a', headers: duplicate }), /Duplicate header/);
});

test('base URL separators fail closed instead of silently changing object-store request routes', async () => {
  const ambiguous = ['/prefix%2Ftenant', '/prefix%2ftenant', '/prefix%5Ctenant', '/prefix%5ctenant', '/prefix\\tenant'];
  for (const path of ambiguous) {
    assert.throws(() => sdk.target(`https://storage.example${path}`, 'file.png'), /encoded slashes or backslashes/);
    for (const name of ['s3', 'oss', 'cos', 'qiniu']) {
      const plugin = await load(name);
      const upload = context(); upload.config.endpoint = `https://storage.example${path}`;
      assert.throws(() => plugin.prepareUpload(upload), /encoded slashes or backslashes/, `${name}: request endpoint`);
      const publicBase = context(); publicBase.config.publicBaseURL = `https://cdn.example${path}`;
      assert.throws(() => plugin.prepareUpload(publicBase), /encoded slashes or backslashes/, `${name}: public base`);
    }
  }
});

test('S3 prepare and finish preserve encoded space, Unicode, percent and literal percent-2F (independent Python signature)', async () => {
  const plugin = await load('s3'), ctx = context();
  const prefix = '/prefix%20space/%E7%85%A7%E7%89%87/%25/%252F';
  const path = `${prefix}/folder/%E7%85%A7%E7%89%87%20%2B%25.png`;
  ctx.config.endpoint = `https://bucket.storage.example${prefix}`;
  ctx.config.publicBaseURL = `https://cdn.example${prefix}`;
  const prepared = plugin.prepareUpload(ctx);
  assert.equal(prepared.url, `https://bucket.storage.example${path}`);
  assert.match(prepared.headers.authorization, /Signature=052209972d49fb6c17c9977d75cc5ae0ad4dd5f6269d42f0db794e0451efdcf2$/);
  assert.deepEqual(plain(plugin.finishUpload({ ...ctx, prepared, response: response('') })),
    { url: `https://cdn.example${path}`, remoteID: ctx.objectKey });
});
