# AGENTS.md

Repo-specific invariants and non-obvious traps for AI agents working on uPic. For general build/architecture reference, see [docs/development.md](docs/development.md) and [docs/STATUS.md](docs/STATUS.md).

## Project & Git Hygiene

- `project.yml` is the single source of truth for Xcode targets, settings, and build numbers. Never hand-edit `uPic.xcodeproj/project.pbxproj`; edit `project.yml` and run `./Scripts/generate-project.sh`.
- Keep `MARKETING_VERSION >= 2.0.0`. Never revert it to `1.0`—macOS 1.x paid-user Pro grandfathering (`AppTransaction.originalAppVersion`) depends on it.
- Xcode builds often dirty `uPic.xcodeproj/xcshareddata/xcschemes/*.xcscheme`. Revert unrelated scheme churn (`git checkout -- uPic.xcodeproj/xcshareddata/xcschemes/`) before committing.

## Official Plugins Immutability

- `PluginCatalog` enforces immutable `(id, version) -> sha256` digests. **Any** change under `OfficialPlugins/<id>/` (`manifest.json`, `plugin.mjs`, protocol helpers, or `locales/*.json`) **must** bump `manifest.json` `version` (e.g. `1.0.0` → `1.0.1`), otherwise existing installs fail bootstrap with `PluginFailure.alreadyInstalled`.
- Set `minHostVersion` on each new plugin release to the oldest supported uPic marketing version (strict major.minor.patch). Keep it unchanged for compatible fixes. List only actual native requirements in `requiredCapabilities`. Bundled plugins must work with the version in `project.yml`. Never repack historical versions, including TestFlight builds.
- After plugin or SDK edits regenerate affected scripts and declarations, update `OfficialPluginUpdateTests` and the [official versions table](OfficialPlugins/README.md), run the checks below and `node --test Scripts/Validation/plugin-release.test.mjs` after packaging.

## Release boundaries

Read the [release runbook](docs/release/app-and-plugins.md) before a release. Report each platform, build, plugin version and publication result separately.

- `ci.yml` validates pushes, PRs and manual runs. App archives embed the checked-out official resources. TestFlight and App Store uploads are independent of online plugin distribution.
- Run **Publish Plugins** (`plugin-artifacts.yml`) once on reviewed main only when authorized to publish every changed official plugin and synchronize both directories. It validates the full batch, publishes immutable archives and compatible feeds, pushes `gee1k/uPic-Plugins/registry.json` and mirrors it to R2. Never hand-edit official entries or upload candidate JSON. Reruns skip unchanged content.
- Plugin publication may precede App Store availability. Keep [legacy offers](Scripts/legacy-plugin-releases.json) and their archives intact for old clients. Verify minimum host selection, capabilities, retained releases, both directories and public downloads. Website download links are maintained separately.
- The public registry’s `validate.yml` checks main pushes, PRs and manual runs. Keep its scripts in the job without publishing credentials. `UPIC_PLUGINS_TOKEN` is scoped to that repository.
- `publish-sdk.yml` publishes npm on `sdk-v*` tags or manual `dry_run=false`. Obtain separate authorization for SDK releases, application distribution and website deployments.

## Copy & Localization

- **No defensive or implementation-justifying copy**: Never explain App Sandbox constraints, "App Store sandboxed version", or internal mechanics to users in UI or docs. State the direct user action.
- **Canonical terms**: `链接格式` (`Link Format`, never `输出格式`/`复制格式`), `图片格式` (`Image Format`), `远端文件` (`Remote File`), `其他文件` (`Files` for non-media filter), `第三方` (`Third-Party`).
- **Typography & grammar**: Use `“”` in Chinese (never `「」`) and curly quotes `“”` / `’` in English. Branch singular/plural explicitly—never write `file(s)` or literal `"成功链接"`.
- **Catalog contract**: Every entry in `zh-Hans.lproj/Localizable.strings` must satisfy `key == value` with identical `%@` placeholder counts in `en.lproj/Localizable.strings`. Always run `python3 Scripts/check-localization.py --report-unlocalized` (`0 errors, 0 review candidates`).

## UI & State Gotchas

- **iOS `Form` + `Menu`**: `Menu { ... } label: { Label(...) }` inside a SwiftUI `Form` expands ~250pt of blank vertical space. Apply `.buttonStyle(.bordered)` and `.controlSize(.small)` on the `Menu`.
- **macOS narrow rows (~460pt Settings)**: Allow row titles to wrap (`.fixedSize(horizontal: false, vertical: true)`), mark trailing status pills/buttons `.fixedSize()`, and wrap multi-control rows in `ViewThatFits(in: .horizontal)`.
- **Modal error collisions**: Sheets that present errors inline must increment/decrement `AppModel.modalErrorPresenterCount` so `RootView` suppresses duplicate global alerts.
- **Destination subtitles**: Format via `StorageService.destinationSubtitle(for:state:)` so provider names are not repeated when the destination name already matches the service.
- **Embedded vs. modal Cancel**: `DestinationEditor` Cancel in embedded inspector mode reverts immediately without confirmation (`FileSaveRulesUITests` contract); only modal sheets prompt on unsaved edits.

## macOS Integrations & Shortcuts

- `Scripts/upic-upload.sh` is copied into `uPic.app/Contents/Resources/` with mode `0644` (non-executable for Mac App Store review) and invoked as `/bin/bash /Applications/uPic.app/Contents/Resources/upic-upload.sh`. Standalone executable scripts are exported via Settings with `0755`. `shortcuts run -o <file>` **must** pass `--output-type public.plain-text` (never `public.utf8-plain-text`, which macOS `shortcuts` silently drops without writing the output file).
- `Config/Shortcuts/*.shortcut` are Apple-signed archives that **must** chain `UploadToUPic` → `is.workflow.actions.text.combine` (`New Lines`) → `is.workflow.actions.output` so `shortcuts run` emits uploaded URLs. If `UploadToUPic` AppIntent parameters change, regenerate via `python3 Scripts/generate-shortcuts.py` on an iCloud-signed-in Mac and verify zero personal account/email strings appear in `strings Config/Shortcuts/*.shortcut`.

## Verification & Safety

- Standard pre-commit checks:
  - `python3 Scripts/check-localization.py --report-unlocalized`
  - `npm --prefix PluginSDK run check && npm --prefix PluginSDK run package`
  - `swift test --package-path Packages/UPicKit`
- To build the isolated macOS visual review host (`uPic-macOS-ComponentReview.app`), always build `-scheme uPic-macOS-PresentationUITests -configuration Debug-ShareTesting -destination 'platform=macOS' build-for-testing` (never `-target uPic-macOS-ComponentReview`).
- Never delete or overwrite real user destinations or history in the local macOS library or iCloud-signed-in simulators.
- Never archive/upload TestFlight builds, change App Store pricing, or submit App Store review unless explicitly requested by the user.
