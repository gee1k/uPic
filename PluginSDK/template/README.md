# uPic Plugin Starter Template

A minimal starter template for building a third-party **uPic** upload plugin with `@upic/plugin-sdk`. It demonstrates a multipart upload request, `{ url, id }` JSON response parsing, and bilingual UI localization (`locales/en.json` and `locales/zh-Hans.json`).

## Quick Start

Requires **Node.js 22.13+ or 24+**.

```sh
# 1. Scaffold a new plugin folder from npm
mkdir my-plugin && cd my-plugin
npm install --no-save @upic/plugin-sdk
cp -R node_modules/@upic/plugin-sdk/template/. .
npm install
# (If you already copied this template folder, run `npm install` inside it.)

# 2. Edit manifest.json, locales/{en,zh-Hans}.json, and plugin.mjs for your service

# 3. Build plugin.js and package a .upicplugin archive
npx --no-install upic-plugin-build --plugin .
npx --no-install upic-plugin-build --plugin . --check
npx --no-install upic-plugin-package --plugin . --out ./dist
```

Optional strict JSDoc type checking:

```sh
npm install --save-dev typescript@7.0.2
npx --no-install tsc --project tsconfig.json
```

## Authoring Rules

- Replace `example.custom-upload` with your own reverse-DNS plugin ID (do not use `app.upic.*`).
- Keep `allowedHosts` least-privilege (explicit HTTPS hostnames only; use `endpointFields` for user-supplied HTTP or HTTPS endpoints).
- Split provider helpers into local `.mjs` modules with static `import` statements; only `prepareUpload` / `finishUpload` (and optional `prepareDelete` / `finishDelete` with `"object.delete"`) are exported as entry hooks.
- Dynamic `import()`, `require`, `fetch`, Node/browser globals, `eval`, and `Promise` are rejected at build time.
- All `defaultValue` values are strings (e.g. `"true"` / `"false"` for toggles).
- Keep `locales/en.json` and `locales/zh-Hans.json` in sync with `manifest.json`. See `node_modules/@upic/plugin-sdk/docs/` for `upload.naming`, `config.multiline`, `object.delete`, `metadata.localization`, and crypto capabilities.

## Release & In-App Updates

1. Set `minHostVersion` to the oldest supported uPic version, bump `version` for every package change, and set `updateURL` if you offer updates. Then build and package.
   ```sh
   npx --no-install upic-plugin-build --plugin .
   npx --no-install upic-plugin-package --plugin . --out ./dist
   ```
2. Upload `./dist/<id>-<version>.upicplugin` to **GitHub Releases** (or Cloudflare R2 / any HTTPS host). Users can double-click `.upicplugin` or paste its HTTPS URL in uPic's Plugins view.
3. If you offer updates, generate the update index. For an existing feed, pass `--previous ./previous.json` to preserve older releases.
   ```sh
   npx --no-install upic-plugin-update generate \
     --package ./dist/<id>-<version>.upicplugin \
     --package-url https://github.com/<owner>/<repo>/releases/download/v<version>/<id>-<version>.upicplugin \
     --out ./dist/update.json

   npx --no-install upic-plugin-update verify \
     --metadata ./dist/update.json \
     --package ./dist/<id>-<version>.upicplugin
   ```
4. To list your plugin in the community directory, submit a PR to **[gee1k/uPic-Plugins](https://github.com/gee1k/uPic-Plugins)**.

## Troubleshooting

| Error | Fix |
| --- | --- |
| `Unknown required runtime capability` | Check valid capability names in `node_modules/@upic/plugin-sdk/docs/COMPATIBILITY.md`. |
| Package refuses to overwrite existing version | Bump `manifest.version` before repackaging (`--overwrite` is for unpublished local dev only). |
| App requires authorization after install | Review the plugin's network scope and fields in uPic's Plugins view to grant trust. |
| App reports unsupported capability | Update uPic to the latest version, or remove unused capabilities from `manifest.json`. |
