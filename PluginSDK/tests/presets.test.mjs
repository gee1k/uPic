import test from 'node:test';
import assert from 'node:assert/strict';
import { validateManifest } from '../scripts/update-format.mjs';
import { localizationSlots, parseLocalizationCatalog } from '../scripts/localization.mjs';

function baseManifest(overrides = {}) {
  return {
    id: 'example.cloud',
    name: 'Cloud',
    version: '1.1.0',
    sdkVersion: 2,
    publisher: 'Example',
    description: 'Cloud storage',
    entry: 'plugin.js',
    allowedHosts: [],
    endpointFields: ['endpoint'],
    requiredCapabilities: ['metadata.localization', 'config.presets'],
    defaultLocale: 'en',
    fields: [
      { id: 'endpoint', label: 'Endpoint', type: 'text', required: true },
      { id: 'region', label: 'Region', type: 'text', required: true, defaultValue: 'us-east-1' },
      { id: 'secretKey', label: 'Secret', type: 'secret', required: true },
    ],
    ...overrides,
  };
}

test('config.presets accepts editable text options, endpointComposer, and multi-variant presets with localization slots', () => {
  const manifest = baseManifest({
    presets: [
      {
        id: 'r2',
        name: 'Cloudflare R2',
        subtitle: 'Connect an R2 bucket',
        brand: 'cloudflare',
        matchHostSuffixes: ['.r2.cloudflarestorage.com'],
        fieldOverrides: {
          region: { defaultValue: 'auto', hiddenWhenDefault: true, help: 'Usually auto.' },
        },
        endpointComposer: {
          targetField: 'endpoint',
          mode: 'appendPath',
          parts: [
            { id: 'apiAddress', label: 'Account API URL', pattern: 'url', forbidPath: true },
            { id: 'bucketName', label: 'Bucket Name', pattern: 'bucket' },
          ],
        },
      },
      {
        id: 'amazon',
        name: 'Amazon S3',
        brand: 'amazon',
        matchHostSuffixes: ['.amazonaws.com', '.amazonaws.com.cn'],
        fieldOverrides: {
          region: {
            defaultValue: 'us-east-1',
            options: [
              { value: 'us-east-1', label: 'US East (N. Virginia)' },
              { value: 'cn-north-1', label: 'China (Beijing)' },
            ],
          },
        },
        endpointComposer: {
          targetField: 'endpoint',
          mode: 'template',
          template: 'https://{bucket}.s3.{region}.amazonaws.com',
          templateRules: [
            { field: 'region', prefix: 'cn-', template: 'https://{bucket}.s3.{region}.amazonaws.com.cn' },
          ],
          parts: [
            { id: 'bucket', label: 'Bucket Name', pattern: 'bucket' },
          ],
        },
      },
    ],
  });

  validateManifest(manifest);
  const slots = localizationSlots(manifest);
  assert.ok(slots.has('presets.r2.name'));
  assert.ok(slots.has('presets.r2.subtitle'));
  assert.ok(slots.has('presets.r2.fields.region.help'));
  assert.ok(slots.has('presets.r2.endpointComposer.parts.apiAddress.label'));
  assert.ok(slots.has('presets.amazon.fields.region.options.us-east-1.label'));
  assert.ok(slots.has('presets.amazon.endpointComposer.parts.bucket.label'));

  const catalogBytes = Buffer.from(JSON.stringify({
    'presets.amazon.name': 'Amazon S3',
    'presets.amazon.fields.region.options.us-east-1.label': '美国东部（弗吉尼亚北部）us-east-1',
    'presets.amazon.endpointComposer.parts.bucket.label': '存储桶名称',
  }), 'utf8');
  const parsed = parseLocalizationCatalog(catalogBytes, manifest);
  assert.equal(parsed['presets.amazon.endpointComposer.parts.bucket.label'], '存储桶名称');
});

test('config.presets validation fails closed when capability is missing or template/preset declarations are malformed', () => {
  assert.throws(() => validateManifest(baseManifest({
    requiredCapabilities: ['metadata.localization'],
    fields: [
      { id: 'endpoint', label: 'Endpoint', type: 'text', required: true },
      { id: 'region', label: 'Region', type: 'text', required: true, options: [{ value: 'us-east-1', label: 'US East' }] },
    ],
  })), /config\.presets/);

  assert.throws(() => validateManifest(baseManifest({
    requiredCapabilities: ['metadata.localization'],
    presets: [{ id: 'r2', name: 'R2' }],
  })), /config\.presets/);

  assert.throws(() => validateManifest(baseManifest({
    endpointComposer: {
      targetField: 'region',
      mode: 'template',
      template: 'https://{bucket}.example.com',
      parts: [{ id: 'bucket', label: 'Bucket', pattern: 'bucket' }],
    },
  })), /endpointFields/);

  const endpointComposer = {
    targetField: 'endpoint',
    mode: 'template',
    template: 'http://{bucket}.example.com',
    parts: [{ id: 'bucket', label: 'Bucket', pattern: 'bucket' }],
  };
  assert.doesNotThrow(() => validateManifest(baseManifest({ endpointComposer })));
  assert.throws(() => validateManifest(baseManifest({
    endpointComposer: { ...endpointComposer, template: 'ftp://{bucket}.example.com' },
  })), /HTTP or HTTPS URL template/);

  assert.throws(() => validateManifest(baseManifest({
    presets: [{
      id: 'bad-secret-hide',
      name: 'Bad',
      fieldOverrides: { secretKey: { defaultValue: 'x', hiddenWhenDefault: true } },
    }],
  })), /non-secret/);

  assert.throws(() => validateManifest(baseManifest({
    presets: [{
      id: 'bad-rule',
      name: 'Bad Rule',
      endpointComposer: {
        targetField: 'endpoint',
        mode: 'template',
        template: 'https://upload-{region}.example.com',
        templateRules: [{ field: 'region', equals: 'z0', prefix: 'z', template: 'https://upload.example.com' }],
      },
    }],
  })), /exactly one/);
});
