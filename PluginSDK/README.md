# @upic/plugin-sdk

ESM helpers, TypeScript/JSDoc types, and build/packaging CLI for **[uPic](https://upic.svend.cc/en/)** plugins on macOS, iOS, and iPadOS.

Each plugin implements its provider request, signing, and response parsing. `upic-plugin-build` bundles your modules and imported SDK helpers into a standalone `plugin.js` executed inside uPic.

> Community plugin registry & starter template: **[gee1k/uPic-Plugins](https://github.com/gee1k/uPic-Plugins)**

## Quick Start

Requires **Node.js 22.13+ or 24+**.

```sh
# 1. Create a directory, fetch @upic/plugin-sdk, and copy the starter template
mkdir my-plugin && cd my-plugin
npm install --no-save @upic/plugin-sdk
cp -R node_modules/@upic/plugin-sdk/template/. .
npm install

# 2. Build, verify, and package into a .upicplugin archive
npx --no-install upic-plugin-build --plugin .
npx --no-install upic-plugin-build --plugin . --check
npx --no-install upic-plugin-package --plugin . --out ./dist
```

Optional strict JSDoc type checking:

```sh
npm install --save-dev typescript@7.0.2
npx --no-install tsc --project tsconfig.json
```

## Plugin Structure

A plugin directory contains `manifest.json`, `plugin.mjs` (plus optional local `.mjs` modules), optional `locales/*.json`, and the generated `plugin.js`.

### `manifest.json`

```json
{
  "id": "com.example.my-uploader",
  "name": "My Uploader",
  "version": "1.0.0",
  "minHostVersion": "2.1.3",
  "publisher": "Your Name",
  "description": "Upload files to My Service.",
  "entry": "plugin.js",
  "allowedHosts": [],
  "endpointFields": ["endpoint"],
  "requiredCapabilities": ["metadata.localization"],
  "defaultLocale": "en",
  "localizations": {
    "en": "locales/en.json",
    "zh-Hans": "locales/zh-Hans.json"
  },
  "fields": [
    {
      "id": "endpoint",
      "label": "Upload Endpoint",
      "type": "text",
      "required": true,
      "placeholder": "https://upload.example.com/upload"
    },
    {
      "id": "token",
      "label": "API Token",
      "type": "secret",
      "required": true,
      "credentialRole": "secret"
    }
  ]
}
```

- `fields`: `text`, `secret` (`credentialRole`: `"identifier"` or `"secret"`, optional `multiline: true`), `choice` (`options: [{ value, label }]`, max 100), `toggle` (`defaultValue`: `"true"` or `"false"` — all `defaultValue` values are strings).
- Use `endpointFields` for user-configured HTTP or HTTPS destinations. The host checks the scheme, hostname and effective port for every request, including preparation steps and deletion. Use `allowedHosts` for fixed HTTPS APIs on port 443.
- Starting with `@upic/plugin-sdk` 0.17.0 on npm, `endpoint` and `target` accept HTTP and HTTPS by default. The previous npm release was 0.15.3. Rebuild plugins that bundle older helpers to support HTTP on compatible hosts. Use `{ allowHTTP: false }` for services that require HTTPS.

### `plugin.mjs`

Export two synchronous functions (`prepareUpload` and `finishUpload`). Both return plain JSON values and must not depend on shared mutable state between calls.

```js
import { field, jsonResponse, resultURL, secret, validateFile } from '@upic/plugin-sdk';

/**
 * @param {import('@upic/plugin-sdk').UPicContext} ctx
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload}
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  return {
    url: resultURL(field(ctx, 'endpoint')),
    method: 'POST',
    headers: { Authorization: `Bearer ${secret(ctx, 'token')}` },
    body: { kind: 'multipart', fileField: 'file', fields: {} },
    idempotent: false,
  };
}

/**
 * @param {import('@upic/plugin-sdk').UPicFinishContext} ctx
 * @returns {import('@upic/plugin-sdk').UPicResult}
 */
export function finishUpload(ctx) {
  const data = jsonResponse(ctx.response, { statuses: [200, 201], label: 'My Service' });
  return {
    url: resultURL(data.url),
    remoteID: typeof data.id === 'string' && data.id ? data.id : undefined,
  };
}
```

- **Request bodies (`body.kind`)**:
  - `'file'`: stream raw file bytes directly (`PUT` / `POST`).
  - `'multipart'`: host builds streaming `multipart/form-data` with `fileField` and `fields`.
  - `'json-base64'`: host Base64-encodes file bytes into `fileField` alongside `fields` (sets `Content-Type: application/json` if omitted).
- **Preflight (`preflight`)**: optional array of up to 16 `MKCOL` requests run before the upload (e.g. WebDAV nested directories).
- **Remote delete**: declare `"object.delete"` in `requiredCapabilities` and export synchronous `prepareDelete(ctx)` / `finishDelete(ctx)` ([docs/OBJECT-DELETE.md](docs/OBJECT-DELETE.md)).
- **Sandbox constraints**: static local `.mjs` imports and `@upic/plugin-sdk` only. Dynamic `import()`, `require`, Node/browser globals (`fetch`, `Buffer`, `URL`, `process`, timers), `eval`, `Function`, `globalThis`, and `Promise` are rejected at build time. Never log or throw raw server bodies or credentials.

## Helpers

| Export | Description |
| --- | --- |
| `text(value, label)` | Require non-empty string without control characters |
| `field(ctx, name, fallback?)` | Read single-line config value from `ctx.config` |
| `secret(ctx, name)` / `optionalSecret(ctx, name)` | Read single-line credential from `ctx.secrets` (multiline PEMs are read directly from `ctx.secrets`) |
| `validateFile(ctx)` / `safePath(value)` | Validate file metadata/digests and reject `.` / `..` path segments |
| `encode(value)` / `encodePath(value)` | RFC 3986 UTF-8 encoding (`encodePath` preserves `/`) |
| `endpoint(base)` / `target(base, key)` | Strict HTTP or HTTPS base URL parser & path joiner (rejects `%2F`, `%5C`, `\`) |
| `resultURL(value)` | Validate final HTTP or HTTPS result URL (1–65535 port, max 8192 UTF-8 bytes) |
| `utcTimestamp(seconds)` | Format host task timestamp as UTC |
| `hexBase64(hex)` / `urlBase64(base64)` | Hex-to-Base64 and URL-safe Base64 (padded) helpers |
| `convertBytes(value, { from, to, padding? })` | Strict `hex` / `base64` / `base64url` conversion |
| `decodeUTF8(value, { encoding })` | Decode encoded bytes (max 32 KiB) to strict UTF-8 |
| `queryString(entries)` | RFC 3986 query string builder preserving order and duplicate keys |
| `expectStatus(response, options?)` | Validate 2xx or explicit HTTP status codes without echoing bodies |
| `jsonResponse(response, options?)` / `jsonObject(value, label?)` | Validate HTTP status and parse top-level / nested JSON objects |
| `responseBody(response)` / `deleteJSONResponse(response, options?)` | Read upload (`body`) or delete (`bodyText`) response text and parse `object.delete` JSON |
| `responseHeader(response, name)` | Case-insensitive header lookup rejecting ambiguous duplicate keys |
| `digest(algorithm, text, encoding?)` / `base64(text)` | Native UTF-8 digest (`sha512`, `sha384`, `sha256`, `sha1`, `md5`) and Base64 |
| `hmac({ algorithm, key, message, encoding?, keyEncoding? })` | Native HMAC with explicit `keyEncoding` (`utf8` / `hex` / `base64`) |
| `digestBytes(options)` / `hmacBytes(options)` | Binary digest/HMAC for encoded small metadata ([docs/BINARY-CRYPTO.md](docs/BINARY-CRYPTO.md)) |
| `randomBytes(options?)` / `hkdfSHA256(options)` | Native CSPRNG & HKDF-SHA256 ([docs/KEY-MATERIAL.md](docs/KEY-MATERIAL.md)) |
| `rsaSign(options)` | Fixed RSA PKCS#1 v1.5 / SHA-256 signing ([docs/RSA.md](docs/RSA.md)) |
| `ecdsaP256Sign(options)` / `ecdsaP256Verify(options)` | Fixed P-256 / SHA-256 signing & verification ([docs/ECDSA.md](docs/ECDSA.md)) |
| `pbkdf2SHA256(options)` | Fixed PBKDF2-HMAC-SHA256 key derivation ([docs/PBKDF2.md](docs/PBKDF2.md)) |
| `aesGCMSeal/Open` / `chachaPolySeal/Open` | Small-metadata AEAD via CryptoKit ([docs/AEAD.md](docs/AEAD.md)) |

Full helper semantics and edge cases: [docs/HELPERS.md](docs/HELPERS.md) · Type definitions: [types.d.ts](types.d.ts).

## Runtime Capabilities

Starting with SDK 0.17.0, set `minHostVersion` to the oldest uPic app version supported by each new package, for example `2.1.3`. Bump the plugin’s `version` whenever its contents or minimum requirement change. The npm dependency version belongs in `package.json`. Existing archives without a minimum remain readable.

Declare any optional runtime capabilities in `manifest.json` under `requiredCapabilities`:

| Capability | Purpose | Spec |
| --- | --- | --- |
| `upload.naming` | Client-controlled `filename` or `objectKey` via `fileSaveCapability` | [FILE-SAVING.md](docs/FILE-SAVING.md) |
| `upload.steps` | Bounded pre-upload HTTP or HTTPS requests (up to 4, e.g. OAuth2 token refresh or album lookup/creation) | [COMPATIBILITY.md](docs/COMPATIBILITY.md) |
| `metadata.localization` | Bundled `locales/*.json` UI translations | [LOCALIZATION.md](docs/LOCALIZATION.md) |
| `config.multiline` | Multiline `text` / `secret` editor fields (e.g. PEM, JSON) | [MULTILINE.md](docs/MULTILINE.md) |
| `config.presets` | Multi-variant service presets (`presets`), editable `text` preset dropdowns (`options`), and declarative `endpointComposer` | [COMPATIBILITY.md](docs/COMPATIBILITY.md) |
| `object.delete` | Remote deletion hooks (`prepareDelete` / `finishDelete`) | [OBJECT-DELETE.md](docs/OBJECT-DELETE.md) |
| `crypto.sha384` / `crypto.sha512` | Text SHA-384 / SHA-512 digest & HMAC | [COMPATIBILITY.md](docs/COMPATIBILITY.md) |
| `crypto.bytes` | Binary digest / HMAC on encoded small metadata | [BINARY-CRYPTO.md](docs/BINARY-CRYPTO.md) |
| `crypto.randombytes` / `crypto.hkdf.sha256` | Secure random bytes & HKDF-SHA256 | [KEY-MATERIAL.md](docs/KEY-MATERIAL.md) |
| `crypto.rsa.pkcs1v15.sha256` | RSA PKCS#1 v1.5 / SHA-256 signing | [RSA.md](docs/RSA.md) |
| `crypto.ecdsa.p256.sha256` | ECDSA P-256 / SHA-256 signing & verification | [ECDSA.md](docs/ECDSA.md) |
| `crypto.pbkdf2.sha256` | PBKDF2-HMAC-SHA256 password derivation | [PBKDF2.md](docs/PBKDF2.md) |
| `crypto.aes.gcm` / `crypto.chacha20poly1305` | Small-metadata AEAD encryption/decryption | [AEAD.md](docs/AEAD.md) |

## CLI & Publishing Updates

This package ships three CLI binaries:

- `upic-plugin-build --plugin . [--check]` — Bundle `plugin.mjs` into `plugin.js` and validate `manifest.json` & `locales/*.json`.
- `upic-plugin-package --plugin . --out ./dist [--overwrite]` — Build and create a `.upicplugin` archive (pass `--overwrite` during local development to replace an existing version).
- `upic-plugin-update generate|verify` — Generate and verify an HTTPS + SHA-256 update index.

Upload `dist/<id>-<version>.upicplugin` to **GitHub Releases**, Cloudflare R2, or any HTTPS host. To enable in-app update checks, set `"updateURL"` in `manifest.json` and host the generated JSON:

```sh
npx --no-install upic-plugin-update generate \
  --package ./dist/com.example.my-uploader-1.0.0.upicplugin \
  --package-url https://github.com/<owner>/<repo>/releases/download/v1.0.0/com.example.my-uploader-1.0.0.upicplugin \
  --out ./update.json

npx --no-install upic-plugin-update verify \
  --metadata ./update.json \
  --package ./dist/com.example.my-uploader-1.0.0.upicplugin
```

For an existing update feed, download its current JSON first and pass `--previous ./previous.json` to `generate`. This keeps the last legacy offer at the root and adds version-gated offers to `releases`. New clients choose the highest compatible release before downloading. The downloadable bytes and minimum host version must match the offer.

Full release & update verification contract: [docs/UPDATES.md](docs/UPDATES.md) · Official plugin protocol notes: [docs/PROTOCOLS.md](docs/PROTOCOLS.md) · Included runnable samples: `examples/`.

## License

[Apache License 2.0](LICENSE)
