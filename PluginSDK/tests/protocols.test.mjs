import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { createHash, createHmac } from 'node:crypto';
import vm from 'node:vm';
import { build } from 'esbuild';
import { fileURLToPath } from 'node:url';

const plugins = ['s3', 'oss', 'cos', 'qiniu', 'see', 'imgur', 'github', 'lsky', 'webdav', 'custom-http'];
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
    config: {
      endpoint: 'https://bucket.storage.example',
      publicBaseURL: 'https://cdn.example/images',
      region: 'us-east-1',
      bucket: 'examplebucket',
      owner: 'octocat',
      repo: 'images',
      branch: 'main',
      method: 'POST',
      bodyMode: 'multipart',
      fileField: 'file',
      responseURLTemplate: 'data.url',
    },
    secrets: {
      accessKey: 'test-access',
      secretKey: 'test-secret',
      apiKey: 'test-see',
      clientID: 'test-client',
      token: 'test-token',
      username: 'dav-user',
      password: 'dav-password',
      authorization: 'Bearer custom-secret',
    },
    file: { name: '照片 +%.png', mimeType: 'image/png', size: 3,
      sha256: 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad', md5: '900150983cd24fb0d6963f7d28e17f72' },
    objectKey: 'folder/照片 +%.png', timestamp: '2020-09-13T12:27:40Z', nowSeconds: 1600000060,
    ...extra,
  };
}
function deleteContext(extra = {}) {
  const base = context();
  return {
    config: base.config,
    secrets: base.secrets,
    record: {
      remoteKey: base.objectKey,
      remoteID: 'a'.repeat(40),
      url: 'https://cdn.example/images/folder/%E7%85%A7%E7%89%87%20%2B%25.png',
      filename: base.file.name,
    },
    timestamp: base.timestamp,
    nowSeconds: base.nowSeconds,
    ...extra,
  };
}
function response(body, status = 200) { return { status, headers: {}, body: typeof body === 'string' ? body : JSON.stringify(body) }; }
function deleteResponse(bodyText, status = 204) {
  const text = typeof bodyText === 'string' ? bodyText : JSON.stringify(bodyText);
  return { status, headers: {}, bodyText: text, body: text };
}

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
  for (const base of ['ftp://example.com', 'https://user@example.com', 'https://example.com?x=1', 'https://example.com/#x',
    'https://example.com/../x', 'https://example.com/%2E%2e/x', 'https://example.com:99999', 'https://example.com/\r\nx']) {
    assert.throws(() => sdk.target(base, 'a.png'));
  }
  assert.throws(() => sdk.target('https://example.com', 'a/../b'), /Dot path/);
});

const expectedCapabilities = {
  s3: ['upload.naming', 'metadata.localization', 'object.delete', 'config.presets'],
  oss: ['upload.naming', 'metadata.localization', 'object.delete', 'config.presets'],
  cos: ['upload.naming', 'metadata.localization', 'object.delete', 'config.presets'],
  qiniu: ['upload.naming', 'metadata.localization', 'object.delete', 'config.presets'],
  see: ['metadata.localization'],
  imgur: ['metadata.localization', 'upload.steps'],
  github: ['upload.naming', 'metadata.localization', 'object.delete'],
  lsky: ['metadata.localization', 'object.delete'],
  webdav: ['upload.naming', 'metadata.localization', 'object.delete'],
  'custom-http': ['config.multiline', 'metadata.localization'],
};

for (const name of plugins) {
  test(`${name}: manifest matches ABI, bilingual localization is complete, and standalone script runs without Node or browser globals`, async () => {
    const manifest = JSON.parse(await readFile(new URL(`${name}/manifest.json`, root), 'utf8'));
    for (const key of ['id', 'name', 'version', 'minHostVersion', 'publisher', 'description', 'entry', 'allowedHosts', 'endpointFields', 'fields']) assert.ok(Object.hasOwn(manifest, key), key);
    const controlsKey = ['s3', 'oss', 'cos', 'qiniu', 'github', 'webdav'].includes(name);
    assert.ok(!Object.hasOwn(manifest, 'sdkVersion'));
    assert.equal(manifest.fileSaveCapability, controlsKey ? 'objectKey' : undefined);
    assert.match(manifest.minHostVersion, /^\d+\.\d+\.\d+$/);
    assert.deepEqual(manifest.requiredCapabilities, expectedCapabilities[name]);
    assert.equal(manifest.entry, 'plugin.js');
    assert.match(manifest.version, /^\d+\.\d+\.\d+$/);
    assert.equal(manifest.defaultLocale, 'zh-Hans');
    assert.deepEqual(manifest.localizations, { en: 'locales/en.json', 'zh-Hans': 'locales/zh-Hans.json' });
    assert.equal(new Set(manifest.fields.map(field => field.id)).size, manifest.fields.length);
    for (const field of manifest.fields) {
      assert.equal(typeof field.required, 'boolean');
      if (field.type === 'secret') {
        assert.equal(field.credentialRole, ['accessKey', 'clientID', 'username'].includes(field.id) ? 'identifier' : 'secret');
      }
    }
    for (const field of manifest.endpointFields) assert.equal(manifest.fields.find(item => item.id === field)?.type, 'text');
    // Verify bilingual catalog completeness for every manifest display slot.
    for (const localePath of Object.values(manifest.localizations)) {
      const catalog = JSON.parse(await readFile(new URL(`${name}/${localePath}`, root), 'utf8'));
      assert.equal(typeof catalog['plugin.name'], 'string');
      assert.ok(catalog['plugin.name'].trim().length > 0);
      assert.equal(typeof catalog['plugin.description'], 'string');
      for (const field of manifest.fields) {
        assert.ok(typeof catalog[`fields.${field.id}.label`] === 'string' && catalog[`fields.${field.id}.label`].trim().length > 0, `${name}/${localePath}: ${field.id}.label`);
        if (field.help !== undefined) assert.equal(typeof catalog[`fields.${field.id}.help`], 'string', `${name}/${localePath}: ${field.id}.help`);
        if (field.placeholder !== undefined) assert.equal(typeof catalog[`fields.${field.id}.placeholder`], 'string', `${name}/${localePath}: ${field.id}.placeholder`);
        for (const option of field.options ?? []) {
          assert.ok(typeof catalog[`fields.${field.id}.options.${option.value}.label`] === 'string', `${name}/${localePath}: ${field.id}.options.${option.value}.label`);
        }
      }
    }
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
    if (manifest.requiredCapabilities.includes('object.delete')) {
      const delCtx = deleteContext();
      const delPrepared = plain(realm.prepareDelete(delCtx));
      assert.ok(['DELETE', 'POST'].includes(delPrepared.method), `${name}: delete method`);
      assert.equal(typeof delPrepared.headers, 'object');
      const delHost = new URL(delPrepared.url).hostname;
      const delAllowed = manifest.allowedHosts.includes(delHost) || manifest.endpointFields.some(field => delCtx.config[field] && new URL(delCtx.config[field]).hostname === delHost);
      assert.equal(delAllowed, true, `${name}: delete destination is permitted by the manifest`);
      assert.throws(() => realm.finishDelete({ ...delCtx, response: deleteResponse('SECRET echoed by delete', 403) }),
        error => /HTTP 403/.test(error.message) && !error.message.includes('SECRET'));
    }
  });
}
test('S3 includes bucket path, session token and exact file hash, without an ACL change', async () => {
  const plugin = await load('s3'), ctx = context();
  ctx.config.endpoint = ' https://account.r2.cloudflarestorage.com/photos ';
  ctx.config.region = ' AUTO '; ctx.secrets.sessionToken = 'temporary';
  const prepared = plugin.prepareUpload(ctx);
  assert.equal(prepared.url, 'https://account.r2.cloudflarestorage.com/photos/folder/%E7%85%A7%E7%89%87%20%2B%25.png');
  assert.equal(prepared.headers['x-amz-content-sha256'], ctx.file.sha256);
  assert.match(prepared.headers.authorization, /\/auto\/s3\/aws4_request/);
  assert.match(prepared.headers.authorization, /x-amz-security-token/);
  assert.equal(prepared.headers['x-amz-acl'], undefined);
  assert.equal(prepared.expiresAt, ctx.nowSeconds + 900);
});
test('OSS requires the bucket in canonical URI, normalizes oss- region prefix, and signs its security token', async () => {
  const plugin = await load('oss'), ctx = context(); ctx.config.region = 'cn-hangzhou'; ctx.secrets.sessionToken = 'temporary';
  const prepared = plugin.prepareUpload(ctx);
  assert.equal(prepared.headers['content-md5'], 'kAFQmDzST7DWlj99KOF/cg==');
  assert.equal(prepared.headers['x-oss-security-token'], 'temporary');
  assert.equal(prepared.headers['x-oss-content-sha256'], 'UNSIGNED-PAYLOAD');
  const prefixed = structuredClone(ctx); prefixed.config.region = ' OSS-cn-hangzhou ';
  assert.equal(plugin.prepareUpload(prefixed).headers.authorization, prepared.headers.authorization);
  const delCtx = deleteContext(); delCtx.config.region = 'oss-cn-hangzhou';
  assert.match(plugin.prepareDelete(delCtx).headers.authorization, /\/cn-hangzhou\/oss\/aliyun_v4_request/);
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
  assert.equal(prepared.headers.Accept, 'application/json');
  assert.equal(prepared.body.fields.is_private, '0');
  assert.equal(prepared.body.fields.domain, undefined);
  assert.equal(prepared.idempotent, false);

  // Strip accidental Bearer prefix / surrounding whitespace from apiKey and scheme/slash from optional domain.
  const messy = context();
  messy.secrets.apiKey = '  Bearer test-see  ';
  messy.config.domain = ' https://i.see.li/ ';
  const messyPrepared = plugin.prepareUpload(messy);
  assert.equal(messyPrepared.headers.Authorization, 'test-see');
  assert.equal(messyPrepared.body.fields.domain, 'i.see.li');

  const blankDomain = context();
  blankDomain.config.domain = '   ';
  assert.equal(plugin.prepareUpload(blankDomain).body.fields.domain, undefined);

  for (const badDomain of ['https://', 'https://i.see.li/path', 'i.see.li?a=1', 'bad..domain', 'user@i.see.li']) {
    const invalid = context();
    invalid.config.domain = badDomain;
    assert.throws(() => plugin.prepareUpload(invalid), /Invalid S\.EE share domain/);
  }

  assert.deepEqual(plain(plugin.finishUpload({
    ...ctx,
    prepared,
    response: response({
      code: 200,
      success: true,
      message: 'success',
      data: { url: 'https://i.see.you/2026/02/11/dm3K/a.png', page: 'https://s.ee/share', file_id: 42 },
    }),
  })), { url: 'https://i.see.you/2026/02/11/dm3K/a.png', remoteID: '42' });

  for (const badBody of [
    { code: 0, data: { url: 'https://cdn.example/a.png' } },
    { code: -1, message: 'Unauthorized', data: '' },
    { code: 400, data: { url: 'https://cdn.example/a.png' } },
    { code: 200, success: false, data: { url: 'https://cdn.example/a.png' } },
    { code: 200, data: null },
  ]) {
    assert.throws(() => plugin.finishUpload({ ...ctx, prepared, response: response(badBody) }), /did not confirm/);
  }
  for (const fileID of ['', {}, [], false, Number.MAX_SAFE_INTEGER + 1]) {
    assert.throws(() => plugin.finishUpload({ ...ctx, prepared,
      response: response({ code: 200, data: { url: 'https://cdn.example/a.png', file_id: fileID } }) }), /invalid file ID/);
  }
  assert.equal(plugin.finishUpload({ ...ctx, prepared,
    response: response({ code: 200, data: { url: 'https://cdn.example/a.png', file_id: 'file-42' } }) }).remoteID, 'file-42');
  assert.equal(plugin.finishUpload({ ...ctx, prepared,
    response: response({ code: 200, data: { url: 'https://cdn.example/a.png' } }) }).remoteID, undefined);
});
test('Imgur supports Client-ID, Access Token, OAuth2 Refresh Token renewal, and album targeting', async () => {
  const plugin = await load('imgur'), ctx = context();
  assert.equal(plugin.prepareUpload(ctx).headers.Authorization, 'Client-ID test-client');
  assert.equal(plugin.prepareUpload(ctx).body.fields.album, undefined);

  // Anonymous Client-ID mode supports explicit album ID / deletehash, rejects title lookup.
  const anonAlbum = context();
  anonAlbum.config.albumMode = 'id';
  anonAlbum.config.album = 'anonDeleteHash123';
  assert.equal(plugin.prepareUpload(anonAlbum).body.fields.album, 'anonDeleteHash123');
  anonAlbum.config.albumMode = 'title';
  assert.throws(() => plugin.prepareUpload(anonAlbum), /Access Token or Refresh Token/);

  // Static Access Token mode (no album / by ID).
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

  // Refresh Token + Album Name (existing album found).
  const refreshCtx = context();
  refreshCtx.config.authMode = 'refreshToken';
  refreshCtx.config.albumMode = 'title';
  refreshCtx.config.album = 'uPic 上传记录';
  refreshCtx.config.albumPrivacy = 'public';
  assert.throws(() => plugin.prepareUpload(refreshCtx), /clientSecret is required/);
  refreshCtx.secrets.clientSecret = 'test-secret';
  assert.throws(() => plugin.prepareUpload(refreshCtx), /refreshToken is required/);
  refreshCtx.secrets.refreshToken = 'test-refresh';

  const step0 = plugin.prepareUpload(refreshCtx);
  assert.equal(step0.nextRequest.method, 'POST');
  assert.equal(step0.nextRequest.url, 'https://api.imgur.com/oauth2/token');
  assert.match(step0.nextRequest.body, /grant_type=refresh_token/);
  assert.match(step0.nextRequest.body, /client_id=test-client/);
  assert.match(step0.nextRequest.body, /client_secret=test-secret/);
  assert.match(step0.nextRequest.body, /refresh_token=test-refresh/);

  const step1 = plugin.prepareUpload({
    ...refreshCtx,
    step: { index: 1, state: step0.state, response: response({ access_token: 'fresh-access-1', token_type: 'bearer' }) },
  });
  assert.equal(step1.nextRequest.method, 'GET');
  assert.equal(step1.nextRequest.url, 'https://api.imgur.com/3/account/me/albums');
  assert.equal(step1.nextRequest.headers.Authorization, 'Bearer fresh-access-1');

  const hitUpload = plugin.prepareUpload({
    ...refreshCtx,
    step: {
      index: 2,
      state: step1.state,
      response: response({ success: true, data: [{ id: 'other1', title: 'Other' }, { id: 'alb42', title: 'uPic 上传记录' }] }),
    },
  });
  assert.equal(hitUpload.url, 'https://api.imgur.com/3/image');
  assert.equal(hitUpload.headers.Authorization, 'Bearer fresh-access-1');
  assert.equal(hitUpload.body.fields.album, 'alb42');

  // Refresh Token + Album Name (missing album -> auto-create -> upload).
  const step2Create = plugin.prepareUpload({
    ...refreshCtx,
    step: { index: 2, state: step1.state, response: response({ success: true, data: [{ id: 'other1', title: 'Other' }] }) },
  });
  assert.equal(step2Create.nextRequest.method, 'POST');
  assert.equal(step2Create.nextRequest.url, 'https://api.imgur.com/3/album');
  assert.equal(step2Create.nextRequest.headers.Authorization, 'Bearer fresh-access-1');
  assert.match(step2Create.nextRequest.body, /privacy=public/);
  assert.match(step2Create.nextRequest.body, /title=uPic/);

  const createdUpload = plugin.prepareUpload({
    ...refreshCtx,
    step: { index: 3, state: step2Create.state, response: response({ success: true, data: { id: 'newAlb99' } }) },
  });
  assert.equal(createdUpload.url, 'https://api.imgur.com/3/image');
  assert.equal(createdUpload.headers.Authorization, 'Bearer fresh-access-1');
  assert.equal(createdUpload.body.fields.album, 'newAlb99');

  // OAuth failure never reflects provider body.
  assert.throws(
    () => plugin.prepareUpload({ ...refreshCtx, step: { index: 1, state: step0.state, response: response('SECRET_OAUTH_ERR', 401) } }),
    error => !error.message.includes('SECRET_OAUTH_ERR')
  );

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
  for (const value of ['javascript:alert(1)', 'ftp://cdn.example/a', 'https://user@cdn.example/a', 'http://user@cdn.example/a', 'https://cdn.example/a\nb']) assert.throws(() => sdk.resultURL(value));
  assert.equal(sdk.resultURL('http://cdn.example/a'), 'http://cdn.example/a');
  assert.equal(sdk.resultURL('http://cdn.example:8080/a?x=1'), 'http://cdn.example:8080/a?x=1');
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

test('S3, OSS, COS and Qiniu remote delete match independent Python signing vectors', async () => {
  const s3 = await load('s3');
  const s3Del = plain(s3.prepareDelete(deleteContext()));
  assert.equal(s3Del.method, 'DELETE');
  assert.equal(s3Del.url, 'https://bucket.storage.example/folder/%E7%85%A7%E7%89%87%20%2B%25.png');
  assert.equal(s3Del.headers['x-amz-content-sha256'], 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
  assert.match(s3Del.headers.authorization, /Signature=2e19f9a9e4ff63efc9b3254828780ef33bd20b4be5922a24f15874d407f34c5d$/);
  assert.deepEqual(plain(s3.finishDelete({ ...deleteContext(), response: deleteResponse('', 204) })), { deleted: true });
  assert.throws(() => s3.finishDelete({ ...deleteContext(), response: deleteResponse('<Error><Code>AccessDenied</Code></Error>', 200) }), /delete error/);

  const oss = await load('oss');
  const ossCtx = deleteContext();
  ossCtx.config.region = 'cn-hangzhou';
  const ossDel = plain(oss.prepareDelete(ossCtx));
  assert.equal(ossDel.method, 'DELETE');
  assert.match(ossDel.headers.authorization, /Signature=065100e3818601a8c78f3afafa1a02e90eedc8443a5771ed0bce6a7b7c821ed0$/);
  assert.deepEqual(plain(oss.finishDelete({ ...ossCtx, response: deleteResponse('', 204) })), { deleted: true });
  assert.throws(() => oss.finishDelete({ ...ossCtx, response: deleteResponse('<Error><Code>NoSuchKey</Code></Error>', 200) }), /delete error/);

  const cos = await load('cos');
  const cosDel = plain(cos.prepareDelete(deleteContext()));
  assert.equal(cosDel.method, 'DELETE');
  assert.match(cosDel.headers.authorization, /q-signature=876084ed825617a9d8e3494e61c039d2f07b33ef$/);
  assert.deepEqual(plain(cos.finishDelete({ ...deleteContext(), response: deleteResponse('', 204) })), { deleted: true });
  assert.throws(() => cos.finishDelete({ ...deleteContext(), response: deleteResponse('<Error><Code>Denied</Code></Error>', 200) }), /delete error/);

  const qiniu = await load('qiniu');
  const qiniuDel = plain(qiniu.prepareDelete(deleteContext()));
  assert.equal(qiniuDel.method, 'POST');
  assert.equal(qiniuDel.url, 'https://rs.qiniuapi.com/delete/ZXhhbXBsZWJ1Y2tldDpmb2xkZXIv54Wn54mHICslLnBuZw==');
  assert.equal(qiniuDel.headers.Host, 'rs.qiniuapi.com');
  assert.equal(qiniuDel.headers.Authorization, 'Qiniu test-access:wBJzh_W72YSzKdR59PnPSrXtnyA=');
  assert.deepEqual(plain(qiniu.finishDelete({ ...deleteContext(), response: deleteResponse('', 200) })), { deleted: true });
  assert.deepEqual(plain(qiniu.finishDelete({ ...deleteContext(), response: deleteResponse('{}', 200) })), { deleted: true });
  assert.throws(() => qiniu.finishDelete({ ...deleteContext(), response: deleteResponse('{"error":"no such file"}', 200) }), /delete error/);
});

test('GitHub Contents API handles json-base64 PUT, raw/jsDelivr URLs, blob SHA remoteID and JSON DELETE', async () => {
  const plugin = await load('github');
  const ctx = context();
  ctx.secrets.token = 'Bearer ghp_synthetic_token';
  const prepared = plain(plugin.prepareUpload(ctx));
  assert.equal(prepared.method, 'PUT');
  assert.equal(prepared.url, 'https://api.github.com/repos/octocat/images/contents/folder/%E7%85%A7%E7%89%87%20%2B%25.png');
  assert.equal(prepared.headers.Authorization, 'Bearer ghp_synthetic_token');
  assert.equal(prepared.headers['X-GitHub-Api-Version'], '2022-11-28');
  assert.deepEqual(prepared.body, { kind: 'json-base64', fileField: 'content', fields: { message: 'Upload via uPic', branch: 'main' } });
  assert.equal(prepared.resultURL, 'https://raw.githubusercontent.com/octocat/images/main/folder/%E7%85%A7%E7%89%87%20%2B%25.png');
  assert.equal(prepared.idempotent, false);

  const cdnCtx = context();
  cdnCtx.config.customBaseURL = 'https://cdn.jsdelivr.net/gh/octocat/images@main';
  cdnCtx.config.commitMessage = 'Add screenshot';
  const cdnPrepared = plain(plugin.prepareUpload(cdnCtx));
  assert.equal(cdnPrepared.body.fields.message, 'Add screenshot');
  assert.equal(cdnPrepared.resultURL, 'https://cdn.jsdelivr.net/gh/octocat/images@main/folder/%E7%85%A7%E7%89%87%20%2B%25.png');

  const sha = '95b966ae1c166bd92f8ae7d1c313e738c731dfc3';
  const finished = plain(plugin.finishUpload({ ...cdnCtx, prepared: cdnPrepared, response: response({ content: { sha } }, 201) }));
  assert.deepEqual(finished, { url: cdnPrepared.resultURL, remoteID: sha });
  assert.throws(() => plugin.finishUpload({ ...cdnCtx, prepared: cdnPrepared, response: response({ content: { sha: 'not-a-sha' } }, 201) }), /blob SHA/);

  const delCtx = deleteContext();
  delCtx.record.remoteID = sha;
  const delPrepared = plain(plugin.prepareDelete(delCtx));
  assert.equal(delPrepared.method, 'DELETE');
  assert.equal(delPrepared.url, 'https://api.github.com/repos/octocat/images/contents/folder/%E7%85%A7%E7%89%87%20%2B%25.png');
  assert.deepEqual(JSON.parse(delPrepared.body), { message: 'Delete via uPic', sha, branch: 'main' });
  assert.deepEqual(plain(plugin.finishDelete({ ...delCtx, response: deleteResponse({ content: null, commit: { sha: '1'.repeat(40) } }, 200) })), { deleted: true });
  assert.throws(() => plugin.prepareDelete({ ...delCtx, record: { ...delCtx.record, remoteID: '' } }), /sha/i);
});

test('Lsky Pro v2 handles upload, subpath/suffix normalization, strategy_id, remoteID key and DELETE', async () => {
  const plugin = await load('lsky');
  const ctx = context();
  ctx.config.endpoint = 'https://img.example.com/lsky/api/v1/upload';
  ctx.config.strategyId = '3';
  ctx.secrets.token = 'Bearer 1|synthetic-lsky';
  const prepared = plain(plugin.prepareUpload(ctx));
  assert.equal(prepared.method, 'POST');
  assert.equal(prepared.url, 'https://img.example.com/lsky/api/v1/upload');
  assert.equal(prepared.headers.Authorization, 'Bearer 1|synthetic-lsky');
  assert.equal(prepared.headers.Accept, 'application/json');
  assert.deepEqual(prepared.body, { kind: 'multipart', fileField: 'file', fields: { strategy_id: '3' } });
  assert.equal(prepared.idempotent, false);

  const badStrategy = context();
  badStrategy.config.strategyId = 'abc';
  assert.throws(() => plugin.prepareUpload(badStrategy), /positive integer/);

  const finished = plain(plugin.finishUpload({
    ...ctx,
    prepared,
    response: response({ status: true, message: 'success', data: { key: 'U3mMLH', links: { url: 'https://img.example.com/i/U3mMLH.png', delete_url: 'https://img.example.com/secret' } } }),
  }));
  assert.deepEqual(finished, { url: 'https://img.example.com/i/U3mMLH.png', remoteID: 'U3mMLH' });
  assert.throws(() => plugin.finishUpload({ ...ctx, prepared, response: response({ status: false, message: 'SECRET' }) }),
    error => /did not confirm/.test(error.message) && !error.message.includes('SECRET'));

  const delCtx = deleteContext();
  delCtx.config.endpoint = 'https://img.example.com/lsky';
  delCtx.record.remoteID = 'U3mMLH';
  const delPrepared = plain(plugin.prepareDelete(delCtx));
  assert.equal(delPrepared.method, 'DELETE');
  assert.equal(delPrepared.url, 'https://img.example.com/lsky/api/v1/images/U3mMLH');
  assert.equal(delPrepared.headers.Authorization, 'Bearer test-token');
  assert.deepEqual(plain(plugin.finishDelete({ ...delCtx, response: deleteResponse({ status: true, message: '删除成功' }, 200) })), { deleted: true });
  assert.deepEqual(plain(plugin.finishDelete({ ...delCtx, response: deleteResponse('', 204) })), { deleted: true });
  assert.throws(() => plugin.finishDelete({ ...delCtx, response: deleteResponse({ status: false, message: 'SECRET' }, 200) }),
    error => /did not confirm/.test(error.message) && !error.message.includes('SECRET'));
});

test('WebDAV supports Basic Auth PUT, ordered MKCOL preflight, flat paths, nesting limit and DELETE', async () => {
  const plugin = await load('webdav');
  const ctx = context({ objectKey: '2026/12/照片 目录/a +%.png' });
  ctx.config.endpoint = 'https://dav.example.com/dav/uploads';
  ctx.config.publicBaseURL = 'https://cdn.example.com/uploads';
  const prepared = plain(plugin.prepareUpload(ctx));
  const expectedAuth = 'Basic ' + Buffer.from('dav-user:dav-password').toString('base64');
  assert.equal(prepared.method, 'PUT');
  assert.equal(prepared.url, 'https://dav.example.com/dav/uploads/2026/12/%E7%85%A7%E7%89%87%20%E7%9B%AE%E5%BD%95/a%20%2B%25.png');
  assert.equal(prepared.headers.Authorization, expectedAuth);
  assert.equal(prepared.headers['Content-Type'], 'image/png');
  assert.deepEqual(prepared.body, { kind: 'file' });
  assert.equal(prepared.idempotent, true);
  assert.deepEqual(prepared.preflight, [
    { method: 'MKCOL', url: 'https://dav.example.com/dav/uploads/2026/', headers: { Authorization: expectedAuth } },
    { method: 'MKCOL', url: 'https://dav.example.com/dav/uploads/2026/12/', headers: { Authorization: expectedAuth } },
    { method: 'MKCOL', url: 'https://dav.example.com/dav/uploads/2026/12/%E7%85%A7%E7%89%87%20%E7%9B%AE%E5%BD%95/', headers: { Authorization: expectedAuth } },
  ]);
  assert.deepEqual(plain(plugin.finishUpload({ ...ctx, prepared, response: response('', 201) })), {
    url: 'https://cdn.example.com/uploads/2026/12/%E7%85%A7%E7%89%87%20%E7%9B%AE%E5%BD%95/a%20%2B%25.png',
    remoteID: ctx.objectKey,
  });

  // Flat path or disabled MKCOL omits preflight.
  assert.equal(plugin.prepareUpload(context({ objectKey: 'single.png' })).preflight, undefined);
  const noMkcol = context({ objectKey: 'a/b/c.png' });
  noMkcol.config.createDirectories = 'false';
  assert.equal(plugin.prepareUpload(noMkcol).preflight, undefined);

  // Reject colon in Basic username and >16 nested directories.
  const badUser = context();
  badUser.secrets.username = 'bad:user';
  assert.throws(() => plugin.prepareUpload(badUser), /colon/);
  const tooDeep = context({ objectKey: Array.from({ length: 17 }, (_, i) => `d${i}`).join('/') + '/a.png' });
  assert.throws(() => plugin.prepareUpload(tooDeep), /16 levels/);

  const delCtx = deleteContext();
  delCtx.config.endpoint = 'https://dav.example.com/dav/uploads';
  const delPrepared = plain(plugin.prepareDelete(delCtx));
  assert.equal(delPrepared.method, 'DELETE');
  assert.equal(delPrepared.url, 'https://dav.example.com/dav/uploads/folder/%E7%85%A7%E7%89%87%20%2B%25.png');
  assert.equal(delPrepared.headers.Authorization, expectedAuth);
  assert.deepEqual(plain(plugin.finishDelete({ ...delCtx, response: deleteResponse('', 204) })), { deleted: true });
});

test('Custom HTTP supports POST/PUT, multipart/binary/json-base64, custom headers, extra fields and safe JSON path templates', async () => {
  const plugin = await load('custom-http');
  // 1. Multipart with {{authorization}} injected into custom header + extra fields + query string endpoint.
  const mpCtx = context();
  mpCtx.config.endpoint = 'https://api.example.com/upload?format=json';
  mpCtx.config.method = 'POST';
  mpCtx.config.bodyMode = 'multipart';
  mpCtx.config.fileField = 'upload';
  mpCtx.config.headersJSON = '{\n  "X-API-Key": "{{authorization}}",\n  "X-File-Name": "{{filename}}"\n}';
  mpCtx.config.extraFieldsJSON = '{\n  "bucket": "assets",\n  "mime": "{{mimeType}}",\n  "public": true\n}';
  mpCtx.config.responseURLTemplate = '$.data.files[0]["cdn-url"]';
  mpCtx.secrets.authorization = 'secret-api-key';
  const mpPrepared = plain(plugin.prepareUpload(mpCtx));
  assert.equal(mpPrepared.method, 'POST');
  assert.equal(mpPrepared.url, 'https://api.example.com/upload?format=json');
  assert.equal(mpPrepared.headers['X-API-Key'], 'secret-api-key');
  assert.equal(mpPrepared.headers.Authorization, undefined, 'do not duplicate Authorization when {{authorization}} is used');
  assert.deepEqual(mpPrepared.body, {
    kind: 'multipart',
    fileField: 'upload',
    fields: { bucket: 'assets', mime: 'image/png', public: 'true' },
  });
  assert.equal(mpPrepared.idempotent, false);
  const mpRes = plain(plugin.finishUpload({
    ...mpCtx,
    prepared: mpPrepared,
    response: response({ data: { files: [{ 'cdn-url': 'https://cdn.example.com/pic.png' }] } }),
  }));
  assert.deepEqual(mpRes, { url: 'https://cdn.example.com/pic.png' });

  // 2. Binary PUT with automatic Authorization header and URL template expansion.
  const binCtx = context();
  binCtx.config.endpoint = 'https://api.example.com/raw';
  binCtx.config.method = 'PUT';
  binCtx.config.bodyMode = 'binary';
  binCtx.config.responseURLTemplate = 'https://cdn.example.com/{{data.dir}}/{{data.id}}.png';
  const binPrepared = plain(plugin.prepareUpload(binCtx));
  assert.equal(binPrepared.method, 'PUT');
  assert.equal(binPrepared.headers.Authorization, 'Bearer custom-secret');
  assert.equal(binPrepared.headers['Content-Type'], 'image/png');
  assert.deepEqual(binPrepared.body, { kind: 'file' });
  assert.equal(binPrepared.idempotent, true);
  assert.deepEqual(plain(plugin.finishUpload({
    ...binCtx,
    prepared: binPrepared,
    response: response({ data: { dir: '2026', id: 99 } }),
  })), { url: 'https://cdn.example.com/2026/99.png' });

  // 3. JSON-Base64 mode, plus {{authorization}} in extraFieldsJSON without duplicating Authorization header.
  const jsonCtx = context();
  jsonCtx.config.endpoint = 'https://api.example.com/json';
  jsonCtx.config.method = 'POST';
  jsonCtx.config.bodyMode = 'json-base64';
  jsonCtx.config.fileField = 'content';
  jsonCtx.config.extraFieldsJSON = '{"name":"{{filename}}","api_key":"{{authorization}}"}';
  jsonCtx.secrets.authorization = 'body-only-secret';
  const jsonPrepared = plain(plugin.prepareUpload(jsonCtx));
  assert.equal(jsonPrepared.headers['Content-Type'], 'application/json');
  assert.equal(jsonPrepared.headers.Authorization, undefined, 'do not send unsolicited Authorization header when {{authorization}} is placed in extraFieldsJSON');
  assert.deepEqual(jsonPrepared.body, { kind: 'json-base64', fileField: 'content', fields: { name: '照片 +%.png', api_key: 'body-only-secret' } });

  // 4. Security guards: blocked headers, duplicate headers, prototype traversal, secret redaction.
  const blocked = context();
  blocked.config.headersJSON = '{"Cookie":"session=1"}';
  assert.throws(() => plugin.prepareUpload(blocked), /Disallowed custom header/);
  const mpCT = context();
  mpCT.config.headersJSON = '{"Content-Type":"multipart/form-data"}';
  assert.throws(() => plugin.prepareUpload(mpCT), /multipart mode/);
  const dupField = context();
  dupField.config.extraFieldsJSON = '{"file":"collision"}';
  assert.throws(() => plugin.prepareUpload(dupField), /duplicate fileField/);
  const protoCtx = context();
  protoCtx.config.responseURLTemplate = '__proto__.polluted';
  const protoPrepared = plain(plugin.prepareUpload(protoCtx));
  assert.throws(() => plugin.finishUpload({ ...protoCtx, prepared: protoPrepared, response: response({ data: { url: 'https://cdn.example.com/a.png' } }) }), /Unsafe property/);
});

test('S3 supports optional canned ACL overrides signed with SigV4 while defaulting to no ACL header', async () => {
  const plugin = await load('s3');
  const baseCtx = context();
  const defaultPrepared = plain(plugin.prepareUpload(baseCtx));
  assert.equal(defaultPrepared.headers['x-amz-acl'], undefined);

  const explicitDefaultCtx = context();
  explicitDefaultCtx.config.acl = 'default';
  assert.deepEqual(plain(plugin.prepareUpload(explicitDefaultCtx)), defaultPrepared);

  const canned = ['private', 'public-read', 'public-read-write', 'authenticated-read', 'aws-exec-read', 'bucket-owner-read', 'bucket-owner-full-control'];
  for (const acl of canned) {
    const ctx = context();
    ctx.config.acl = acl;
    const prepared = plain(plugin.prepareUpload(ctx));
    assert.equal(prepared.headers['x-amz-acl'], acl);
    assert.match(prepared.headers.authorization, /SignedHeaders=content-md5;content-type;host;x-amz-acl;x-amz-content-sha256;x-amz-date,/);
    assert.notEqual(prepared.headers.authorization, defaultPrepared.headers.authorization);
    const { authorization: _auth, ...unsignedHeaders } = prepared.headers;
    const resigned = s3Signing.signRequest({
      method: 'PUT',
      path: '/folder/%E7%85%A7%E7%89%87%20%2B%25.png',
      headers: unsignedHeaders,
      payloadHash: ctx.file.sha256,
      timestamp: prepared.headers['x-amz-date'],
      region: 'us-east-1',
      accessKey: ctx.secrets.accessKey,
      secretKey: ctx.secrets.secretKey,
    });
    assert.equal(prepared.headers.authorization, resigned.authorization);
  }

  for (const badACL of ['everyone', 'public-read\r\nX-Injected: 1', 'PUBLIC-READ']) {
    const ctx = context();
    ctx.config.acl = badACL;
    assert.throws(() => plugin.prepareUpload(ctx));
  }
});

test('S3 signs HTTP PUT and DELETE for the configured host and port', async () => {
  const plugin = await load('s3');
  for (const [base, host] of [['http://192.168.1.10:9000', '192.168.1.10:9000'],
    ['http://Storage.Example:80', 'storage.example'], ['http://minio.local:443', 'minio.local:443']]) {
    const upload = context();
    upload.config.endpoint = base + '/photos';
    const deletion = deleteContext({ config: upload.config });
    const put = plugin.prepareUpload(upload);
    const remove = plugin.prepareDelete(deletion);
    assert.equal(put.url, 'http://' + host + '/photos/folder/%E7%85%A7%E7%89%87%20%2B%25.png');
    assert.equal(remove.url, put.url);
    assert.equal(put.headers.host, host);
    assert.equal(remove.headers.host, host);
    assert.match(put.headers.authorization, /^AWS4-HMAC-SHA256 /);
    assert.match(remove.headers.authorization, /^AWS4-HMAC-SHA256 /);
    assert.ok(put.resultURL.startsWith('https://cdn.example/'));
  }
  for (const endpoint of ['ftp://host/bucket', 'http://user:password@host/bucket', 'http://host/bucket?x=1',
    'http://host/bucket#fragment', 'http://host:90000/bucket']) {
    const ctx = context();
    ctx.config.endpoint = endpoint;
    assert.throws(() => plugin.prepareUpload(ctx));
    assert.throws(() => plugin.prepareDelete(deleteContext({ config: ctx.config })));
  }
});

test('every configurable provider uses the chosen HTTP origin for its storage requests', async () => {
  const origin = 'http://storage.example.com:8080';
  const paths = { s3: '/bucket', oss: '', cos: '', qiniu: '', webdav: '/dav', lsky: '/site', 'custom-http': '/upload?dir=a%2Fb' };
  for (const name of plugins) {
    const manifest = JSON.parse(await readFile(new URL(name + '/manifest.json', root), 'utf8'));
    if (!manifest.endpointFields.length) continue;
    assert.ok(Object.hasOwn(paths, name), name);
    const plugin = await load(name);
    const ctx = context();
    ctx.config.endpoint = origin + paths[name];
    const upload = plain(plugin.prepareUpload(ctx));
    assert.equal(new URL(upload.url).origin, origin, name);
    if (name === 'custom-http') assert.equal(upload.url, ctx.config.endpoint);
    if (name === 'lsky') assert.equal(upload.url, origin + '/site/api/v1/upload');
    if (name === 'webdav') assert.deepEqual(upload.preflight.map(step => step.url), [origin + '/dav/folder/']);
    if (typeof plugin.prepareDelete === 'function') {
      const deletion = plugin.prepareDelete(deleteContext({ config: ctx.config }));
      assert.equal(new URL(deletion.url).origin, name === 'qiniu' ? 'https://rs.qiniuapi.com' : origin, name);
    }
    for (const invalid of ['ftp://storage.example', 'http://user@storage.example', 'http://storage.example:65536', 'http://storage.example/#fragment']) {
      ctx.config.endpoint = invalid;
      assert.throws(() => plugin.prepareUpload(ctx), name + ': ' + invalid);
    }
  }
});

test('official plugins allow HTTP public URLs independently of their upload scheme', async () => {
  assert.equal(sdk.target('http://CDN.Example:80/images', 'a b.png').url, 'http://cdn.example/images/a%20b.png');
  assert.equal(sdk.target('http://cdn.example:8080/images', 'a.png').url, 'http://cdn.example:8080/images/a.png');
  assert.equal(sdk.target('http://cdn.example:443/images', 'a.png').url, 'http://cdn.example:443/images/a.png');
  assert.throws(() => sdk.target('http://cdn.example/images', 'a.png', { allowHTTP: false }));
  assert.throws(() => sdk.target('ftp://cdn.example/images', 'a.png'));

  for (const name of ['s3', 'oss', 'cos', 'qiniu', 'webdav']) {
    const plugin = await load(name);
    const ctx = context();
    ctx.config.publicBaseURL = 'http://cdn.example:8080/images';
    const prepared = plain(plugin.prepareUpload(ctx));
    assert.equal(prepared.resultURL, 'http://cdn.example:8080/images/folder/%E7%85%A7%E7%89%87%20%2B%25.png', `${name}: HTTP publicBaseURL`);
    const finishRes = name === 'qiniu' ? response({ key: ctx.objectKey, hash: 'etag' }) : response('');
    assert.equal(plain(plugin.finishUpload({ ...ctx, prepared, response: finishRes })).url, prepared.resultURL, `${name}: finish HTTP URL`);
  }

  const github = await load('github');
  const ghCtx = context();
  ghCtx.config.customBaseURL = 'http://cdn.example.com/gh/octocat/images@main';
  const ghPrepared = plain(github.prepareUpload(ghCtx));
  assert.equal(ghPrepared.resultURL, 'http://cdn.example.com/gh/octocat/images@main/folder/%E7%85%A7%E7%89%87%20%2B%25.png');

  const lsky = await load('lsky');
  const lskyCtx = context();
  const lskyPrepared = plain(lsky.prepareUpload(lskyCtx));
  assert.equal(
    plain(lsky.finishUpload({ ...lskyCtx, prepared: lskyPrepared, response: response({ status: true, data: { key: 'k1', links: { url: 'http://img.example.com/i/1.png' } } }) })).url,
    'http://img.example.com/i/1.png',
  );

  const customHTTP = await load('custom-http');
  const customCtx = context();
  customCtx.config.responseURLTemplate = 'http://img.example.com:8080/{{data.path}}';
  const customPrepared = plain(customHTTP.prepareUpload(customCtx));
  assert.equal(
    plain(customHTTP.finishUpload({ ...customCtx, prepared: customPrepared, response: response({ data: { path: 'a.png' } }) })).url,
    'http://img.example.com:8080/a.png',
  );
});

test('bracketed IPv6 endpoints preserve authority, signed queries and root array responses', async () => {
  const plugin = await load('custom-http');
  const ctx = context();
  for (const host of ['[::1]:9000', '[2001:db8::1]', '[::ffff:192.0.2.1]', '[1:2:3:4:5:6:7:8]']) {
    const base = 'http://' + host + '/bucket';
    assert.equal(sdk.endpoint(base).host, host);
    assert.equal(sdk.target(base, 'a b').url, base + '/a%20b');
    ctx.config.endpoint = base + '?signed=a%2Bb';
    const prepared = plugin.prepareUpload(ctx);
    assert.equal(prepared.url, ctx.config.endpoint);
    for (const path of ['$[0].src', '[0].src']) {
      ctx.config.responseURLTemplate = path;
      const reply = response([{ src: prepared.url }]);
      assert.equal(plugin.finishUpload({ ...ctx, prepared, response: reply }).url, prepared.url);
    }
  }
  for (const host of ['::1', '[::1]:0', '[::1]:65536', '[::1]:', '[:::]', '[foo]', '[::1::2]',
    '[1:2:3]', '[1:2:3:4:5:6:7:8::]', '[::ffff:256.1.1.1]', 'user@[::1]', '[::1]evil']) {
    ctx.config.endpoint = 'https://' + host + '/upload';
    assert.throws(() => sdk.endpoint(ctx.config.endpoint), undefined, host);
    assert.throws(() => plugin.prepareUpload(ctx), undefined, host);
  }
  for (const reply of [response('null'), response('1'), response('SECRET'), response([], 403)]) {
    assert.throws(() => plugin.finishUpload({ ...ctx, response: reply }), error => !error.message.includes('SECRET'));
  }
});

test('regional Qiniu delete signs the selected RS host and never derives one from a custom domain', async () => {
  const plugin = await load('qiniu');
  for (const [upload, rs] of [['upload-z1.qiniup.com', 'rs-z1'], ['upload-ap-southeast-2.qiniup.com', 'rs-ap-southeast-2'],
    ['upload.qiniup.com', 'rs'], ['upload-z0.qiniup.com', 'rs'], ['upload-z2.qiniup.com.example', 'rs']]) {
    const ctx = deleteContext();
    ctx.config.endpoint = 'https://' + upload;
    const request = plugin.prepareDelete(ctx);
    const host = rs + '.qiniuapi.com';
    assert.equal(request.headers.Host, host);
    assert.equal(new URL(request.url).host, host);
    assert.equal(request.headers.Authorization, qiniuSigning.manageToken(ctx.secrets.accessKey, ctx.secrets.secretKey,
      { method: 'POST', host, path: new URL(request.url).pathname }));
  }
});

test('pasted single-line API credentials are trimmed before use', async () => {
  for (const name of ['s3', 'oss', 'cos', 'qiniu', 'imgur', 'github', 'lsky']) {
    const plugin = await load(name);
    const ctx = context();
    ctx.secrets.sessionToken = 'temporary';
    const clean = plain(plugin.prepareUpload(ctx));
    ctx.secrets.token = 'Bearer ' + ctx.secrets.token;
    for (const key of Object.keys(ctx.secrets)) ctx.secrets[key] = '  ' + ctx.secrets[key] + '\n';
    assert.deepEqual(plain(plugin.prepareUpload(ctx)), clean, name);
  }
});

test('S3 and COS sign IPv6 authorities while leaving the Host header to the HTTP client', async () => {
  for (const name of ['s3', 'cos']) {
    const plugin = await load(name);
    const ctx = context();
    ctx.config.endpoint = 'http://[::1]:9000';
    const put = plugin.prepareUpload(ctx);
    const deletion = plugin.prepareDelete(deleteContext({ config: ctx.config }));
    for (const request of [put, deletion]) {
      assert.equal(request.headers.host, undefined);
      assert.equal(new URL(request.url).host, '[::1]:9000');
      assert.match(request.headers.authorization, /host/);
    }
    ctx.config.endpoint = 'http://[::1]:9001';
    assert.notEqual(plugin.prepareUpload(ctx).headers.authorization, put.headers.authorization);
    assert.notEqual(plugin.prepareDelete(deleteContext({ config: ctx.config })).headers.authorization, deletion.headers.authorization);
  }
});
