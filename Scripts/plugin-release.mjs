import { execFileSync } from 'node:child_process';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { isDeepStrictEqual } from 'node:util';
import { pathToFileURL } from 'node:url';
import { readPackage } from '../PluginSDK/scripts/update-format.mjs';
import { createUpdateMetadata, readOffers, verifyUpdateMetadata } from '../PluginSDK/scripts/update-metadata.mjs';
import { compareVersion, validateVersion } from '../PluginSDK/scripts/runtime-requirements.mjs';
import legacyReleases from './legacy-plugin-releases.json' with { type: 'json' };

const base = 'https://plugins.upic.svend.cc/updates';
const ids = Object.keys(legacyReleases);
const json = value => Buffer.from(JSON.stringify(value, null, 2) + '\n');
const filename = offer => `${offer.id}-${offer.version}.upicplugin`;
const packageKey = offer => `updates/packages/${filename(offer)}`;
const packageURL = offer => `${base}/packages/${filename(offer)}`;

function check(condition, message) {
  if (!condition) throw new Error(message);
}

export function marketingVersion(project) {
  const host = project.match(/^[ \t]*MARKETING_VERSION:[ \t]*(["']?)([0-9.]+)\1[ \t]*(?:#.*)?$/m)?.[2];
  validateVersion(host, 'MARKETING_VERSION');
  return host;
}

export async function prepare() {
  const host = marketingVersion(await readFile('project.yml', 'utf8'));
  const catalog = JSON.parse(await readFile('OfficialPlugins/dist/catalog.json'));
  check(catalog.schemaVersion === 1 && isDeepStrictEqual(catalog.plugins.map(p => p.id).sort(), [...ids].sort()),
    'Expected exactly one package for each official plugin');
  const candidates = [];
  for (const entry of catalog.plugins) {
    validateVersion(entry.version);
    validateVersion(entry.minHostVersion, 'minHostVersion');
    check(compareVersion(host, entry.minHostVersion) >= 0, `Bundled ${entry.id} requires a newer app`);
    check(entry.file === filename(entry), `Unexpected filename for ${entry.id}`);
    const archive = await readFile(join('OfficialPlugins/dist', entry.file));
    const { manifest, sha256 } = readPackage(archive);
    const slug = entry.id.slice('app.upic.'.length);
    const source = JSON.parse(await readFile(`OfficialPlugins/${slug}/manifest.json`));
    check(isDeepStrictEqual(manifest, source) && manifest.updateURL === `${base}/${entry.id}.json`
      && entry.sha256 === sha256 && ['id', 'version', 'minHostVersion', 'requiredCapabilities']
        .every(key => isDeepStrictEqual(manifest[key], entry[key])), `Package/catalog mismatch for ${entry.id}`);
    candidates.push({ manifest, archive, sha256 });
  }
  return candidates;
}

function registryEntries(bytes) {
  const registry = JSON.parse(bytes);
  check(registry.schemaVersion === 1 && registry.updateBaseURL === base && Array.isArray(registry.plugins)
    && Number.isFinite(Date.parse(registry.generatedAt)), 'Invalid registry');
  const entries = new Map(registry.plugins.map(p => [p.id, p]));
  check(entries.size === registry.plugins.length && registry.plugins.every(p =>
    (p.tier === 'community' && !p.id.startsWith('app.upic.')) || (p.tier === 'official' && ids.includes(p.id)))
    && ids.every(id => entries.get(id)?.tier === 'official'), 'Missing, duplicate or unexpected official plugin in registry');
  return entries;
}

// Only the official entries are generated. Never silently overwrite a community edit.
function checkRegistry(registry, previous, candidates) {
  const entries = registryEntries(registry);
  const prior = registryEntries(previous);
  const community = map => [...map.values()].filter(p => p.tier === 'community');
  check(isDeepStrictEqual(community(entries), community(prior)), 'Community plugin entries changed');
  for (const { manifest, sha256 } of candidates) {
    const { id, version, minHostVersion, updateURL } = manifest;
    const entry = entries.get(id), old = prior.get(id);
    check(entry.builtIn === true && entry.updateURL === updateURL && entry.version === version
      && entry.minHostVersion === minHostVersion && entry.sha256 === sha256 && entry.packageURL === packageURL(manifest)
      && isDeepStrictEqual(entry.capabilities, manifest.requiredCapabilities ?? [])
      && isDeepStrictEqual(entry.allowedHosts, manifest.allowedHosts), `Registry mismatch for ${id}`);
    validateVersion(old.version);
    check(compareVersion(old.version, version) < 0 ||
      (old.version === version && old.sha256 === sha256 && old.minHostVersion === minHostVersion),
    `Refusing a downgrade or same-version replacement for ${id}`);
  }
}

async function verifyPublished(store, offer) {
  const { id, version } = offer;
  check(offer.packageURL === packageURL(offer), `Unexpected package URL for ${id}`);
  const archive = await store.read(packageKey(offer));
  check(archive, `Missing published package for ${id} ${version}`);
  const { manifest, sha256 } = readPackage(archive.body);
  check(sha256 === offer.sha256 && manifest.id === id && manifest.version === version
    && manifest.minHostVersion === offer.minHostVersion && manifest.updateURL === `${base}/${id}.json`,
  `Published package mismatch for ${id} ${version}`);
}

// Clients predating minHostVersion read only the root. Some existing public roots
// already need config.presets or upload.steps, which uPic 2.0 does not implement.
async function nextIndex(candidate, previous, store, legacy) {
  const { manifest, archive } = candidate;
  const { id } = manifest;
  const offers = readOffers(previous);
  const oldRoot = offers.find(o => !o.minHostVersion);
  check(oldRoot?.id === id, `Missing legacy offer for ${id}`);
  for (const offer of offers) await verifyPublished(store, offer);
  const root = { id, version: legacy.version, packageURL: packageURL({ id, ...legacy }), sha256: legacy.sha256 };
  if (!isDeepStrictEqual(root, oldRoot)) await verifyPublished(store, root);
  const { releases } = createUpdateMetadata(archive, packageURL(manifest), previous);
  const index = { ...root, releases };
  verifyUpdateMetadata(index, archive);
  check(json(index).length <= 65536, `Oversized production index for ${id}`);
  return index;
}

// Plan and verify the whole release before writing. The public directory is
// committed only after all referenced packages and per-plugin feeds are readable.
export async function publish({ candidates, registry, repository, store, legacy = legacyReleases }) {
  check(isDeepStrictEqual(candidates.map(c => c.manifest.id).sort(), [...ids].sort()), 'Incomplete candidate set');
  const prior = await repository.read();
  checkRegistry(registry, prior, candidates);
  const remote = await store.read('registry.json');
  check(remote, 'Missing production registry');
  const after = JSON.parse(registry), before = JSON.parse(remote.body);
  check(Date.parse(after.generatedAt) >= Date.parse(before.generatedAt), 'Refusing a stale registry');
  const packages = [], updates = [];
  for (const candidate of candidates) {
    const { manifest, archive } = candidate;
    const { id } = manifest;
    const key = packageKey(manifest);
    const existing = await store.read(key);
    if (existing) check(existing.body.equals(archive), `Immutable package conflict for ${key}`);
    else packages.push({ key, body: archive });

    const feed = `updates/${id}.json`;
    const current = await store.read(feed);
    check(current && current.body.length <= 65536, `Missing or oversized production index for ${id}`);
    const previous = JSON.parse(current.body);
    const index = await nextIndex(candidate, previous, store, legacy[id]);
    if (!isDeepStrictEqual(index, previous)) updates.push({ key: feed, body: json(index), etag: current.etag });
  }

  const mirror = remote.body.equals(registry) ? [] : [{ key: 'registry.json', body: registry, etag: remote.etag }];
  for (const { key, etag } of [...updates, ...mirror]) check(etag, `Missing ETag for ${key}`);
  await repository.preflight(registry);
  const writes = [];
  async function upload(operation) {
    await store.write(operation);
    const saved = await store.read(operation.key);
    check(saved?.body.equals(operation.body), `Read-back mismatch for ${operation.key}`);
    writes.push(operation.key);
  }
  for (const operation of [...packages, ...updates]) await upload(operation);
  if (!prior.equals(registry)) {
    await repository.commit(registry);
    writes.push('uPic-Plugins/registry.json');
  }
  await repository.verify(registry);
  for (const operation of mirror) await upload(operation);
  return writes;
}

export function registryRepository(directory, expectedHead) {
  const git = (...args) => execFileSync('git', ['-C', directory, ...args], { encoding: 'utf8', stdio: 'pipe' }).trim();
  const path = join(directory, 'registry.json');
  const head = () => git('rev-parse', 'HEAD');
  function checkRemote() {
    check(git('ls-remote', 'origin', 'refs/heads/main').split(/\s/)[0] === head(), 'Registry main changed. Rerun the workflow.');
  }
  return {
    read: () => readFile(path),
    async preflight(registry) {
      check(!git('status', '--porcelain'), 'Expected a clean registry checkout');
      check(head() === expectedHead || (await readFile(path)).equals(registry), 'Registry changed. Rerun the workflow.');
      checkRemote();
      git('push', '--dry-run', 'origin', 'HEAD:refs/heads/main');
    },
    async commit(registry) {
      await writeFile(path, registry);
      git('-c', 'user.name=github-actions[bot]', '-c', 'user.email=41898282+github-actions[bot]@users.noreply.github.com',
        'commit', '-m', 'chore(registry): sync official uPic releases', '--', 'registry.json');
      git('push', 'origin', 'HEAD:refs/heads/main');
    },
    async verify(registry) {
      checkRemote();
      check(git('show', 'HEAD:registry.json') === registry.toString().trim(), 'Registry commit mismatch');
    },
  };
}

function r2Store(directory) {
  const { R2_ACCOUNT_ID: account, R2_BUCKET: bucket, AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY } = process.env;
  check(account && /^[a-zA-Z0-9-]+$/.test(account) && bucket && /^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$/.test(bucket)
    && AWS_ACCESS_KEY_ID && AWS_SECRET_ACCESS_KEY, 'Missing or invalid R2 configuration');
  const endpoint = `https://${account}.r2.cloudflarestorage.com`;
  const input = JSON.parse(execFileSync('aws', ['s3api', 'put-object', '--generate-cli-skeleton', 'input']));
  check('IfMatch' in input && 'IfNoneMatch' in input, 'AWS CLI must support conditional PutObject');
  const path = join(directory, 'object');
  function aws(command, key, ...args) {
    return JSON.parse(execFileSync('aws', ['s3api', command, '--endpoint-url', endpoint,
      '--bucket', bucket, '--key', key, '--output', 'json', ...args], { encoding: 'utf8', stdio: 'pipe' }));
  }
  return {
    async read(key) {
      try {
        const response = aws('get-object', key, path);
        return { body: await readFile(path), etag: response.ETag };
      } catch (error) {
        if (error.stderr?.includes('(NoSuchKey)')) return null;
        throw error;
      }
    },
    async write({ key, body, etag }) {
      await writeFile(path, body);
      aws('put-object', key, '--body', path, '--content-type', etag ? 'application/json' : 'application/octet-stream',
        '--cache-control', etag ? 'public, max-age=300' : 'public, max-age=31536000, immutable',
        ...(etag ? ['--if-match', etag] : ['--if-none-match', '*']));
      console.log('Published', key);
    },
  };
}

async function main() {
  check(process.env.GITHUB_REF === 'refs/heads/main' && process.env.GITHUB_EVENT_NAME === 'workflow_dispatch'
    && process.env.REGISTRY_HEAD, 'Production publishing requires a manual main branch run');
  const candidates = await prepare();
  const registry = await readFile('candidate/registry.json');
  const directory = await mkdtemp(join(tmpdir(), 'upic-release-'));
  try {
    const repository = registryRepository('plugin-registry', process.env.REGISTRY_HEAD);
    const writes = await publish({ candidates, registry, repository, store: r2Store(directory) });
    console.log(`Verified ${writes.length} write(s)`, writes);
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
}

if (process.argv[1] && pathToFileURL(resolve(process.argv[1])).href === import.meta.url) {
  await main();
}
