import assert from 'node:assert/strict';
import { test } from 'node:test';
import { marketingVersion, prepare, publish } from '../plugin-release.mjs';
import { manifest, packageBytes } from '../../PluginSDK/tests/fixtures/package.mjs';
import { createUpdateMetadata } from '../../PluginSDK/scripts/update-metadata.mjs';

const candidates = await prepare();
const base = 'https://plugins.upic.svend.cc/updates';
const bytes = value => Buffer.from(JSON.stringify(value));
const file = ({ id, version }) => `${id}-${version}.upicplugin`;
const packageKey = m => 'updates/packages/' + file(m);
const indexKey = m => 'updates/' + m.id + '.json';

test('the project marketing version accepts matching YAML quotes and inline comments', () => {
  for (const value of ['2.1.3', '"2.1.3"', "'2.1.3'"]) {
    assert.equal(marketingVersion(`settings:\n    MARKETING_VERSION: ${value}  # app\n    CURRENT_PROJECT_VERSION: 143`), '2.1.3');
  }
  for (const line of ['# MARKETING_VERSION: 2.1.3', 'MARKETING_VERSION: "2.1.3\'', 'MARKETING_VERSION: 02.1.3']) {
    assert.throws(() => marketingVersion(line), /MARKETING_VERSION/);
  }
});

function fixture() {
  const objects = new Map(), writes = [], legacy = {};
  const community = { id: 'example.community', tier: 'community', version: '1.0.0' };
  const published = [];
  const plugins = candidates.map(({ manifest: current, sha256 }) => {
    const { id, updateURL, version, minHostVersion, requiredCapabilities, allowedHosts } = current;
    // Simulate an old root which already requires capabilities absent from 2.0.
    for (const version of ['0.1.0', '0.2.0']) {
      const old = manifest({ id, version, updateURL, minHostVersion: undefined,
        requiredCapabilities: version === '0.1.0' ? [] : ['config.presets'] });
      const archive = packageBytes(old);
      objects.set(packageKey(old), archive);
      const offer = createUpdateMetadata(archive, base + '/packages/' + file(old));
      if (version === '0.1.0') legacy[id] = { version, sha256: offer.sha256 };
      else {
        objects.set(indexKey(old), bytes(offer));
        published.push({ ...offer, tier: 'official' });
      }
    }
    return { id, version, minHostVersion, sha256, updateURL, packageURL: base + '/packages/' + file(current),
      tier: 'official', builtIn: true, capabilities: requiredCapabilities, allowedHosts };
  });
  const registry = { schemaVersion: 1, updateBaseURL: base, generatedAt: '2026-12-19T00:00:00Z',
    plugins: [...plugins, community] };
  let github = bytes({ ...registry, generatedAt: '2026-12-18T00:00:00Z', plugins: [...published, community] });
  objects.set('registry.json', github);
  const repository = {
    async read() { return github; },
    async preflight() {},
    async commit(body) { github = body; writes.push('github'); },
    async verify(body) { assert.deepEqual(github, body); },
  };
  const store = {
    async read(key) { return objects.has(key) ? { body: objects.get(key), etag: 'old' } : null; },
    async write({ key, body, etag }) {
      assert.equal(etag, objects.has(key) ? 'old' : undefined);
      objects.set(key, body);
      writes.push(key);
    },
  };
  function run(options = {}) {
    return publish({ candidates, registry: bytes(registry), store, repository, legacy, ...options });
  }
  return { run, objects, writes, registry, store, repository, legacy };
}

test('a single publication fixes unsafe legacy roots, ships packages before indexes, then syncs both directories', async () => {
  const f = fixture();
  await f.run();
  assert.equal(f.writes.length, 22);
  assert.ok(f.writes.slice(0, 10).every(key => key.endsWith('.upicplugin')));
  assert.ok(f.writes.slice(10, 20).every(key => key.startsWith('updates/app.upic.')));
  assert.deepEqual(f.writes.slice(20), ['github', 'registry.json']);
  assert.deepEqual(await f.repository.read(), f.objects.get('registry.json'));
  for (const { manifest: m, sha256 } of candidates) {
    const { releases, ...root } = JSON.parse(f.objects.get(indexKey(m)));
    assert.equal(root.version, '0.1.0');
    assert.equal(root.sha256, f.legacy[m.id].sha256);
    assert.deepEqual(releases, [{ id: m.id, version: m.version, minHostVersion: m.minHostVersion,
      packageURL: base + '/packages/' + file(m), sha256 }]);
  }
  assert.deepEqual(await f.run(), []);
  assert.equal(f.writes.length, 22);
});

test('release preflight rejects inconsistent metadata, immutable conflicts and concurrent edits before any writes', async () => {
  const last = candidates.at(-1).manifest;
  for (const field of ['sha256', 'minHostVersion', 'packageURL', 'version', 'capabilities']) {
    const f = fixture();
    f.registry.plugins.find(p => p.id === last.id)[field] = 'wrong';
    await assert.rejects(f.run(), /Registry mismatch/);
    assert.deepEqual(f.writes, []);
  }
  for (const change of [
    f => f.objects.set(packageKey(last), bytes('different')),
    f => f.objects.delete(indexKey(last)),
    f => f.objects.delete(packageKey({ ...last, version: '0.1.0' })),
    f => f.objects.set(packageKey({ ...last, version: '0.2.0' }), bytes('corrupt')),
    f => { f.legacy[last.id].sha256 = '0'.repeat(64); },
    f => { f.registry.plugins.pop(); },
    f => { f.registry.generatedAt = '2020-01-01T00:00:00Z'; },
    f => { f.repository.preflight = async () => { throw new Error('branch changed'); }; },
  ]) {
    const f = fixture();
    change(f);
    await assert.rejects(f.run());
    assert.deepEqual(f.writes, []);
  }
});

test('failed package verification stops before any index is published', async () => {
  const f = fixture();
  const write = f.store.write;
  f.store.write = async op => { await write(op); f.objects.set(op.key, bytes('corrupted')); };
  await assert.rejects(f.run(), /Read-back mismatch/);
  assert.deepEqual(f.writes, [packageKey(candidates[0].manifest)]);
});

test('an interrupted release resumes with the outstanding index and both directories', async () => {
  const f = fixture();
  const remaining = indexKey(candidates.at(-1).manifest);
  const write = f.store.write;
  f.store.write = async op => {
    if (op.key === remaining) throw new Error('interrupted');
    await write(op);
  };
  await assert.rejects(f.run(), /interrupted/);
  assert.equal(f.writes.length, 19);
  f.store.write = write;
  assert.deepEqual(await f.run(), [remaining, 'uPic-Plugins/registry.json', 'registry.json']);
});

test('a failed push leaves the R2 directory unchanged and a failed mirror never duplicates a commit', async () => {
  const f = fixture();
  const { commit } = f.repository;
  f.repository.commit = async () => { throw new Error('push rejected'); };
  await assert.rejects(f.run(), /push rejected/);
  assert.equal(f.writes.length, 20);
  assert.deepEqual(await f.repository.read(), f.objects.get('registry.json'));
  f.repository.commit = commit;
  const { write } = f.store;
  f.store.write = async () => { throw new Error('mirror failed'); };
  await assert.rejects(f.run(), /mirror failed/);
  assert.equal(f.writes.at(-1), 'github');
  f.store.write = write;
  assert.deepEqual(await f.run(), ['registry.json']);
  assert.deepEqual(await f.run(), []);
});

test('a directory-only change mirrors without republishing any plugin', async () => {
  const f = fixture();
  await f.run();
  f.registry.plugins.at(-1).version = '1.0.1';
  f.registry.generatedAt = '2026-12-20T00:00:00Z';
  await f.repository.commit(bytes(f.registry));
  assert.deepEqual(await f.run(), ['registry.json']);
});

test('a single changed plugin keeps its earlier compatible release and skips unchanged plugins', async () => {
  const f = fixture();
  await f.run();
  const current = candidates[0].manifest;
  const next = manifest({ id: current.id, updateURL: current.updateURL, version: '9.0.0', minHostVersion: '3.0.0',
    requiredCapabilities: ['upload.naming'] });
  const archive = packageBytes(next);
  const { releases: [offer] } = createUpdateMetadata(archive, base + '/packages/' + file(next));
  Object.assign(f.registry.plugins[0], offer, { allowedHosts: next.allowedHosts, capabilities: next.requiredCapabilities });
  const changed = [{ manifest: next, archive, sha256: offer.sha256 }, ...candidates.slice(1)];
  assert.deepEqual(await f.run({ candidates: changed }),
    [packageKey(next), indexKey(next), 'uPic-Plugins/registry.json', 'registry.json']);
  const { releases } = JSON.parse(f.objects.get(indexKey(next)));
  assert.deepEqual(releases.map(o => o.version), [next.version, current.version]);
  assert.deepEqual(await f.run({ candidates: changed }), []);
});
