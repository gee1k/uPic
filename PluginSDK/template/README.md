# 第三方插件模板

此目录仅演示 multipart 请求和 `{url,id}` 响应。它没有真实上传服务，也不是可直接使用的图床插件。

复制本目录到你自己的工程（可直接从已安装的 `node_modules/@upic/plugin-sdk/template` 或仓库 `PluginSDK/template` 复制）。模板已自带 `package.json`（声明 `@upic/plugin-sdk`）、协议 `2` 清单及中英双语 `locales/*.json`。使用 Node 22（至少 22.13）或 24 及以上即可安装并构建：

```sh
cd /path/to/my-plugin
npm install
npm install --save-dev typescript@7.0.2   # 可选：启用严格 JSDoc 类型检查
npx --no-install tsc --project tsconfig.json
npx --no-install upic-plugin-build --plugin .
npx --no-install upic-plugin-build --plugin . --check
npx --no-install upic-plugin-package --plugin . --out ./dist
```

安装包已包含构建依赖、预生成的 `.d.mts` 类型声明以及三个 CLI：`upic-plugin-build`、`upic-plugin-package` 和用于生成与校验明文 HTTPS + SHA-256 更新元数据的 `upic-plugin-update`（详见 `node_modules/@upic/plugin-sdk/docs/UPDATES.md`）。不需要克隆 `gee1k/uPic` 源码仓库，也不需要管理任何签名私钥。保留插件工程自己的 `package-lock.json`。

如需本地联调尚未发布的 SDK 变更，可在 `gee1k/uPic/PluginSDK` 中运行 `npm ci && npm pack --pack-destination /path/to/sdk-packages` 生成本地 `.tgz` 后再安装；若为了联合开发而改用 `npm install --save-dev /path/to/uPic/PluginSDK`，npm 会链接源码目录，须先在该 SDK 目录运行 `npm ci`，修改 JSDoc 后运行 `npm run build:types`。仅在插件目录安装 TypeScript 不会为链接的 SDK 补齐构建依赖。

成功时分别输出 `Built 1 portable plugin`、`Packaged 1 plugin(s)`；当前目录应出现 `plugin.js`，`dist/` 下出现以插件 ID / 版本命名的 `.upicplugin` 和本地 `catalog.json`。这些命令不会发布到服务器。

将 `manifest.json` 的 ID、名称、发布者、权限和配置字段替换为自己的值，在 `plugin.mjs` 实现真实协议。可把签名、解析拆到同目录的 `.mjs` 模块，用普通静态 `import`；只有 `prepareUpload` 和 `finishUpload` 两个导出会成为 ABI 入口。`@upic/plugin-sdk` 是正常包导入，源码不依赖官方插件目录的位置。

配置值均为字符串：toggle 的 `defaultValue` 写 `"true"` / `"false"`，不要写 JSON 布尔值；choice `options` 的每项都必须包含字符串 `value` 与 `label`。构建器会指出无效字段所在路径。

需要多行文本或 PEM 时，在 text / secret 字段设置 `multiline: true`，并使用 `sdkVersion: 2`、`requiredCapabilities: ["config.multiline"]`（使用 RSA 时再加其加密能力）。普通文本从 `ctx.config`、私钥从 `ctx.secrets` 直接读取并检查类型，保留原始空白和换行；单行 `field()` / `secret()` 仍拒绝控制字符。不要把私钥声明成普通 text。详见 SDK 的 MULTILINE.md 与 examples/rsa-metadata。

CLI 使用 AST 与词法作用域检查本插件及其模块，动态 `import()`（包括变量路径）、未绑定 `require`、`fetch`/Node/浏览器全局都会报构建错误。入口必须是本地同步函数或 `const` 函数表达式，可调用静态导入的私有模块；不允许 async/generator/非函数入口或入口重新赋值。构建不执行插件，不是安全沙箱；必须同时运行 `tsc`，运行时由原生宿主继续验证。最终目录/ZIP 包含 `manifest.json`、生成的 `plugin.js` 和可选声明的语言文件，不需要在用户设备上安装 Node/npm/SDK。

模板默认采用协议 `2`（`sdkVersion: 2`）并启用 `requiredCapabilities: ["metadata.localization"]`，内联英文默认文案（`defaultLocale: "en"`）并附带 `locales/en.json` 与 `locales/zh-Hans.json` 两份语言目录。目录中的 key 只能覆盖现有字段的显示文案，未声明文件不进入 ZIP，修改翻译也要增加插件版本。文案中的 `%` 与 `{}` 保持字面值；详见安装包内 `docs/LOCALIZATION.md`。如暂不需要多语言目录，可移除 `defaultLocale`、`localizations` 与 `metadata.localization` 声明。

每次改动已发布的产物都增加自己的 `manifest.version`。发布时只需把 `.upicplugin` 上传到 **GitHub Releases**（或 Cloudflare R2 / CDN）；如需启用 uPic 的更新检查与自动更新，在 `manifest.json` 中填写自己的 HTTPS `updateURL`，再运行 `npx --no-install upic-plugin-update generate` 生成明文 `{ id, version, packageURL, sha256 }` JSON 并托管到该地址（详见 SDK 的 `docs/UPDATES.md`）。无需生成或保管任何签名密钥；构建和打包命令不会自动上传发布。

打包到已有路径时，相同 ZIP 字节可重复写入，不同字节默认拒绝并要求版本递增。尚未发布的开发产物可以显式加 `--overwrite`；已安装的宿主仍会拒绝同版本不同内容，所以它不是发行版本更新方法。ZIP 固定时间和顺序，不会仅因文件修改时间改变而触发冲突。

此模板已采用协议 `2`；若使用 SHA-384/512，在 `requiredCapabilities` 中合并 `"crypto.sha384"` 或 `"crypto.sha512"`（两者都用则都声明）。协议 2 保持原来的 hook/JSON 接口；旧宿主会拒绝安装，当前宿主会检查能力，不会等上传完成后才发现缺少算法。构建器核验明确声明，不会猜测源码依赖后自动补字段；详见 SDK 的 COMPATIBILITY.md。

同样，使用 `randomBytes`、`hkdfSHA256` 或 `rsaSign` 时分别声明 `crypto.randombytes`、`crypto.hkdf.sha256`、`crypto.rsa.pkcs1v15.sha256`。它们只处理有上限的内存元数据；RSA 固定 SHA-256/PKCS#1 v1.5，不生成 token、不读取文件或存储密钥。函数合同和限制见 SDK 的 KEY-MATERIAL.md / RSA.md。

若使用小数据 AES-GCM 或 ChaCha20-Poly1305，按实际用途声明 `crypto.aes.gcm` / `crypto.chacha20poly1305`。nonce 默认由宿主生成，显式 nonce 必须在同一密钥下唯一；数据/AAD 各限 32 KiB。这不是上传文件转换能力。详见 SDK 的 AEAD.md。

解密结果保持编码字节。需要 UTF-8 JSON 时使用 `decodeUTF8(encoded, { encoding: 'base64' })` 后再解析；它严格拒绝非法序列、保留 BOM，不需要新的宿主能力。完整合成响应流程见 SDK 的 examples/aead-metadata。

显式字节摘要/HMAC、P-256 签名、密码派生分别需要 `crypto.bytes`、`crypto.ecdsa.p256.sha256`、`crypto.pbkdf2.sha256`。完整能力表与限制见安装包内 `node_modules/@upic/plugin-sdk/docs/COMPATIBILITY.md`；不要把 SDK 的 `0.15.1` 填入 manifest 的 `sdkVersion`。

## 构建和安装遇到错误时

| 问题 | 处理方法 |
| --- | --- |
| 本地链接的 SDK 找不到 `esbuild` | 直接从 npm 安装 `@upic/plugin-sdk`（或使用 `npm pack` 生成的本地 `.tgz`），或在被链接的 SDK 源码目录先运行 `npm ci`。 |
| `requiredCapabilities requires plugin protocol sdkVersion 2` | 将 manifest 协议改为 `2`，保留实际使用的能力声明，重新构建。 |
| `Unknown required runtime capability` | 对照当前 SDK 的完整能力表修正名称；不存在的能力不能通过同意权限启用。 |
| App 提示协议/能力不支持 | 更新 uPic；若必须兼容旧 App，改写插件以只使用旧能力并发布新版本，不要只删掉声明。 |
| App 安装成功但需要授权 | 在插件页检查网络范围、配置字段与发布者后授权；安装不会自动信任第三方代码。 |
| 打包或 App 拒绝同版本不同内容 | 增加自己的 `manifest.version` 后重新构建/打包。`--overwrite` 仅覆盖开发输出，不会绕过宿主检查。 |
| 用户修复旧任务固定的损坏版本 | 提供当时发布的原始 `.upicplugin`；重新编译的同版本新内容不能修复该版本。发布新版只供新任务或明确切换，旧任务仍需要原版本。 |

先通过类型检查，再构建，最后把 `dist/` 中的 `.upicplugin` 通过 uPic 插件页的文件安装入口导入（或直接双击 `.upicplugin` 安装）。模板地址是合成域名；本地构建和 hook 检查不证明真实服务上传成功，接入后仍需用自己的测试服务完成实际上传验证。完成测试后，可将 `.upicplugin` 上传到 **GitHub Releases**（或 R2/CDN），可选使用 `npx --no-install upic-plugin-update generate` 发布明文 `{ id, version, packageURL, sha256 }` 更新 JSON，并提交到社区扩展仓库与注册表 [gee1k/uPic-Plugins](https://github.com/gee1k/uPic-Plugins)。

服务支持客户端改名或对象路径时，声明 `fileSaveCapability: "filename"` 或 `"objectKey"`，同时要求协议 2 与 `upload.naming`；不支持时省略。不要在插件中重新生成名称，使用固定 `ctx.file.name` / `ctx.objectKey`，详见安装包中的 `docs/FILE-SAVING.md`。
