# 运行时能力与兼容性

## 最低宿主版本

从 SDK 0.17.0 起，每个新包需要声明插件版本 `version` 和最低 uPic 版本 `minHostVersion`。两者都使用三段数字，按数值比较。npm 开发工具的版本写在 `package.json`。

宿主根据应用版本选择[兼容更新](UPDATES.md)，并在安装和执行时检查最低版本与实际能力。无法取得应用版本时不会加载有最低要求的包。历史包可省略最低版本。变更最低要求时须递增插件版本。

## 能力声明

```json
{
  "version": "1.0.0",
  "minHostVersion": "2.1.3",
  "requiredCapabilities": ["metadata.localization", "upload.naming"]
}
```

- `requiredCapabilities` 最多 32 项、不可重复；每项最多 64 字节，格式为点分隔的小写标识符（区分大小写，不支持通配符或别名）。
- 未知能力在构建、打包与宿主安装阶段一律拒绝。

| 能力名称 | 宿主提供的能力 | 说明 |
| --- | --- | --- |
| `upload.naming` | 按目标目录/命名规则生成上传文件名或完整对象键（`fileSaveCapability`） | [FILE-SAVING.md](FILE-SAVING.md) |
| `upload.steps` | 上传前最多 4 次 HTTP 或 HTTPS 准备请求（如 OAuth2 `refresh_token` 续期、按名称查询/创建相册），由宿主同步重入 `prepareUpload` 并校验 `allowedHosts` / `endpointFields` | [types.d.ts](../types.d.ts) |
| `metadata.localization` | 插件包自带的静态多语言显示文案（`locales/*.json`） | [LOCALIZATION.md](LOCALIZATION.md) |
| `config.multiline` | `text` / `secret` 字段的原生多行编辑与原样保存（`multiline: true`） | [MULTILINE.md](MULTILINE.md) |
| `config.presets` | 多变体服务预设（`presets`）、文本字段可编辑预设下拉（`options`）与声明式上传地址拼装（`endpointComposer`） | [types.d.ts](../types.d.ts) |
| `object.delete` | 可选远端对象删除钩子 `prepareDelete` / `finishDelete` | [OBJECT-DELETE.md](OBJECT-DELETE.md) |
| `crypto.sha384` / `crypto.sha512` | UTF-8 文本 SHA-384 / SHA-512 摘要与 HMAC | [HELPERS.md](HELPERS.md) |
| `crypto.bytes` | 显式编码小数据二进制摘要与 HMAC（最多 32 KiB） | [BINARY-CRYPTO.md](BINARY-CRYPTO.md) |
| `crypto.randombytes` | 系统安全随机字节（1–1024 字节） | [KEY-MATERIAL.md](KEY-MATERIAL.md) |
| `crypto.hkdf.sha256` | RFC 5869 HKDF-SHA256 密钥派生 | [KEY-MATERIAL.md](KEY-MATERIAL.md) |
| `crypto.rsa.pkcs1v15.sha256` | RSA PKCS#1 v1.5 / SHA-256 签名（2048–4096 位未加密 PEM） | [RSA.md](RSA.md) |
| `crypto.ecdsa.p256.sha256` | ECDSA P-256 / SHA-256 签名与验签（DER / P1363） | [ECDSA.md](ECDSA.md) |
| `crypto.pbkdf2.sha256` | PBKDF2-HMAC-SHA256 密码派生 | [PBKDF2.md](PBKDF2.md) |
| `crypto.aes.gcm` / `crypto.chacha20poly1305` | 小数据 AEAD 认证加解密（12 字节 nonce，16 字节 tag） | [AEAD.md](AEAD.md) |

基础能力（SHA-256 / SHA-1 / MD5、UTF-8 Base64、`file` / `multipart` / `json-base64` 上传体）无需额外声明。

## 信任、权限与故障隔离

- **能力与权限独立**：声明运行时能力不会扩大 `allowedHosts`、`endpointFields` 或文件访问范围，也不自动授予信任。
- **升级审查**：版本升级若新增 `requiredCapabilities`、修改 `fileSaveCapability` / `allowedHosts` / `endpointFields` / `fields` / `publisher` / `updateURL`，宿主会在生效前提示用户确认。
- **故障隔离与原包修复**：单个插件包损坏或不受支持时不会影响其他健康插件；重新导入摘要完全一致的原包可原子恢复损坏目录而不改变既有信任与设置（见 [UPDATES.md](UPDATES.md)）。

## 独立工程开发

使用 `@upic/plugin-sdk`（Node.js 22.13+ 或 24+）即可独立开发插件：

```sh
npm install --save-dev @upic/plugin-sdk typescript@7.0.2
npx --no-install tsc --project tsconfig.json
npx --no-install upic-plugin-build --plugin .
npx --no-install upic-plugin-package --plugin . --out ./dist
```

- 仅支持同目录静态 `.mjs` 模块与 `@upic/plugin-sdk` 根导入；不支持任意 npm 运行时依赖、动态 `import()`、Node/浏览器全局 API 或 `Promise`。
- 社区插件可在 **[gee1k/uPic-Plugins](https://github.com/gee1k/uPic-Plugins)** 提交登记。
