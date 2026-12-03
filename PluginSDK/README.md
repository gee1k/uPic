# uPic Plugin SDK 0.15.1

SDK 提供服务商无关的 ESM 工具、完整 JSDoc/ABI 类型、构建和发布工具。每个插件自己实现请求、签名、规范化和响应处理；SDK 不包含 S3、OSS、COS、七牛或其他服务商协议。

源代码使用 `.mjs`。开发时由锁定版本的 esbuild 静态打包与 tree shaking，输出 QuickJS 可执行的独立 `plugin.js`。用户设备不需要 Node、npm、模块加载器或单独安装 SDK。SDK `0.15.1` 是开发工具版本，manifest 的 `sdkVersion` 是插件协议版本；两者独立。宿主接受协议 1 和 2，二者共享原有同步 hook / JSON 接口。

此前 `UPicSDK` 已经随每个插件内嵌，因此服务商修改原本就可以通过独立插件更新交付。本次重构修正的是代码归属与多余依赖：删除全局 `UPicSDK`，服务协议只存在于对应插件，产物只内嵌实际使用的通用函数。已有 ABI 1 安装包仍能由宿主执行；宿主接口不变。

## 目录与职责

| 路径 | 内容 |
| --- | --- |
| `src/validation.mjs` | 配置/凭据读取、文本/路径/文件元数据/HTTPS 结果检查 |
| `src/encoding.mjs` | RFC 3986 编码、受限 HTTPS 地址解析、Base64 字节转换、UTC 时钟格式 |
| `src/bytes.mjs` | 严格 hex/Base64/Base64URL 字节编码转换与显式 UTF-8 解码；不读取文件 |
| `src/query.mjs` | 保留顺序与重复键的 query 参数编码；不决定服务商签名排序 |
| `src/response.mjs` | HTTP 状态、JSON 对象形状与大小写不敏感响应头读取；不决定上传业务成功 |
| `src/crypto.mjs` | 原生文本摘要、HMAC、Base64 桥接的类型化包装，不实现服务商签名 |
| `src/bytes-crypto.mjs` | 显式编码小数据二进制摘要与 HMAC（`crypto.bytes`） |
| `src/key-material.mjs` | 原生安全随机数、HKDF-SHA256 与 RSA PKCS#1 v1.5/SHA-256 签名包装 |
| `src/ecdsa.mjs` | 固定 P-256/SHA-256 签名与验签包装 |
| `src/pbkdf2.mjs` | 固定 PBKDF2-HMAC-SHA256 密码派生包装 |
| `src/aead.mjs` | 固定 AES-GCM 与 ChaCha20-Poly1305 小数据认证加解密包装 |
| `types.d.ts` | 所有 ABI 字段、请求、响应、hooks、加密编码与错误约定 |
| `index.d.ts` / `declarations/*.d.mts` / `src/index.mjs` | 公共包类型、从 JSDoc 生成的函数声明与按需工具导出 |
| `template/` | 可复制到仓库外的第三方插件模板 |
| `examples/rsa-metadata/` | 保留多行 PEM 的合成签名示例，参与严格类型检查与真实 QuickJS 测试 |
| `examples/aead-metadata/` | 认证解密 → 严格 UTF-8 → JSON 的合成响应示例 |
| `examples/binary-metadata/` | 显式编码小数据摘要/HMAC 的合成签名示例 |
| `examples/ecdsa-metadata/` | P-256/SHA-256 签名与验签的合成示例 |
| `examples/password-metadata/` | PBKDF2-HMAC-SHA256 派生的合成示例 |
| `scripts/` | 单插件/官方集合的 ESM 构建、确定性 ZIP、HTTPS 更新元数据工具 |
| `../OfficialPlugins/<service>/` | 自己的 `plugin.mjs`、可选 `signing.mjs`、manifest 和生成产物 |

## 编写插件

两个 ESM 导出会映射为 ABI 1 全局入口。两个 hook 都必须同步返回 JSON 值，宿主可能在两个不同的 JS 实例中调用它们，不依赖共享可变状态。

```js
import { jsonResponse, secret, resultURL, validateFile } from '@upic/plugin-sdk';

/**
 * @param {import('@upic/plugin-sdk').UPicContext} ctx
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload}
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  return {
    url: 'https://api.example.invalid/upload',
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
  // 此处按本服务的协议检查 HTTP 状态、解析和确认响应。
  // 示例地址与响应并非真实服务；完整错误处理见 template/plugin.mjs。
  const data = jsonResponse(ctx.response, { statuses: [201] });
  return { url: resultURL(data.url) };
}
```

服务协议应放在自己的模块中，例如 `import { signRequest } from './signing.mjs'`。构建器接受本插件目录中的静态 `.mjs` 导入及 `@upic/plugin-sdk`。所有实际读取的模块先经 Acorn AST 与 eslint-scope 词法作用域检查：跨插件路径、Node 模块、所有动态 `import()`（包括变量路径）、未绑定的 `require` 都是构建错误，不是警告。`fetch`、`process`、`Buffer`、`URL`、定时器等宿主未提供的全局，以及 `globalThis`、`eval`、`Function`、`Promise` 的直接访问也会拒绝；普通对象属性或局部同名变量不会误报。允许的是工具列出的便携 ECMAScript 内建对象与 `uPic`。

两个入口必须在 `plugin.mjs` 本地声明为同步、非 generator 的函数，或 `const` 函数表达式/箭头；可用本地 `export { name as prepareUpload }` 别名，禁止后续改写入口绑定。需要共享实现时，在本地同步 hook 内调用静态导入的辅助函数；不直接从其他模块重新导出 hook。

这些是作者工具的静态约束，不执行插件代码，不证明所有返回路径都是合法 JSON，也不承诺识别任意间接代码生成。开发和 CI 必须继续执行 JSDoc `checkJs`；原生宿主在真正执行时检查返回类型、权限、内存和时间限制。打包器不是运行时沙箱。

所有公共工具及重要内部函数都有 JSDoc。`npm run typecheck` 使用 TypeScript 严格 `checkJs` 检查公共运行时工具、官方插件和模板，文档中的参数类型参与检查。完整字段说明见 [types.d.ts](types.d.ts)，工具参数与异常见对应 `.mjs`；不需要另写重复的函数类型声明。分发包携带 TypeScript 从 JSDoc 生成的 `.d.mts`，外部项目无需检查 `node_modules` 内的 JS 源码。修改公共 JSDoc 后运行 `npm run build:types`；`npm run check:types` 和 `npm pack` 的 prepack 检查会拒绝过期声明。真实 tarball 安装回归覆盖模板的严格类型检查、全部公共导出及本地 `upic-plugin-build` / `upic-plugin-package` / `upic-plugin-update`。`endpoint`/`target` 拒绝基址中的编码斜杠 `%2F`、编码反斜杠 `%5C` 和原始反斜杠，不会静默改变路由层级。层级分隔符必须写为 `/`；空格、Unicode、`%25` 及表示字面 `%2F` 的 `%252F` 仍保留。需要把编码分隔符作为路由数据的服务应自行实现 URL 处理，不使用这两个 helper。

## 通用工具

| 导出 | 语义 |
| --- | --- |
| `text(value, label)` | 校验非空字符串和控制字符；错误不包含原值 |
| `field(ctx, name, fallback?)` | 获取普通配置字符串 |
| `secret(ctx, name)` / `optionalSecret(ctx, name)` | 获取单行请求凭据，拒绝控制字符；多行 PEM 从 `ctx.secrets` 读取并交给 `rsaSign` 校验 |
| `validateFile(ctx)` / `safePath(value)` | 校验文件摘要/时钟/键名；拒绝独立 `.`、`..` 路径段 |
| `encode(value)` / `encodePath(value)` | RFC 3986 UTF-8 编码；路径函数保留 `/` 和重复分隔符 |
| `endpoint(base)` / `target(base, key)` | 受限 HTTPS 基址解析；返回编码与解码路径，具体签名选择由插件决定 |
| `resultURL(value)` | 校验 HTTPS 结果，保留带签名的 query 原字节 |
| `utcTimestamp(seconds)` | 使用宿主任务时间格式化 UTC，不读取当前墙上时钟 |
| `hexBase64(hex)` / `urlBase64(base64)` | 原始十六进制字节转 Base64；URL-safe 字母表转换保留 padding |
| `convertBytes(value, { from, to, padding? })` | 严格 hex/Base64/Base64URL 转换，拒绝非规范尾位；Base64 默认带 padding，Base64URL 默认省略 |
| `decodeUTF8(value, { encoding })` | 显式编码字节 → 严格 UTF-8；最多 32 KiB，保留 BOM、NUL 与空白，非法序列报错 |
| `queryString(entries)` | RFC 3986 参数编码，保留顺序、重复名称与空值；空格为 `%20`，不自动排序 |
| `expectStatus(response, options?)` | 检查 2xx 或明确成功状态集合；不回显服务端正文 |
| `jsonResponse(response, options?)` / `jsonObject(value, label?)` | HTTP + JSON 对象解析，以及嵌套对象检查；字段保留 `unknown`，由插件确认业务协议 |
| `responseBody(response)` / `deleteJSONResponse(response, options?)` | 兼容读取上传响应（`body`）与删除响应（`bodyText`）原始正文，以及 `object.delete` JSON 对象解析 |
| `responseHeader(response, name)` | 大小写不敏感读取原始字段值，拒绝歧义重复键；不处理重定向或拆分多值字段 |
| `digest(algorithm, text, encoding?)` / `base64(text)` | 调用原生加密/UTF-8 编码能力 |
| `hmac({ algorithm, key, message, encoding?, keyEncoding? })` | 显式声明输入密钥和输出编码，避免多个位置参数混淆 |
| `digestBytes(options)` / `hmacBytes(options)` | 显式编码的小数据摘要/HMAC，要求协议 2 的 `crypto.bytes`；[合同](docs/BINARY-CRYPTO.md) |
| `randomBytes(options?)` / `hkdfSHA256(options)` | 原生安全随机数与 HKDF，显式编码和固定字节上限；[合同](docs/KEY-MATERIAL.md) |
| `ecdsaP256Sign(options)` / `ecdsaP256Verify(options)` | 固定 P-256/SHA-256，显式 DER/P1363 与外层编码；[合同](docs/ECDSA.md) |
| `pbkdf2SHA256(options)` | 固定 PBKDF2-HMAC-SHA256，显式迭代次数、32 KiB 输入和单次计算预算；[合同](docs/PBKDF2.md) |
| `rsaSign(options)` | 固定 RSA PKCS#1 v1.5/SHA-256，单个未加密 PEM、2048–4096 位；[合同](docs/RSA.md) |
| `aesGCMSeal/Open(options)` / `chachaPolySeal/Open(options)` | 小数据 AEAD，显式 nonce/ciphertext/tag/AAD，默认安全随机 nonce；[合同](docs/AEAD.md) |

SDK 不提供响应业务模型、XML 上传成功判断、签名派生链、canonical request 或 token 策略。这些即使表面相似，也由各服务独立维护与测试。完整语义、异常和使用例子见[通用工具合同](docs/HELPERS.md)。

插件也可以自己携带显示文案：声明默认语言与 `locales/*.json` 部分语言目录，并要求协议 2 的 `metadata.localization`。静态服务名称、说明、表单标签、帮助、占位和选项标签由插件包提供，配置值和权限不翻译；[目录与打包合同](docs/LOCALIZATION.md)。

## 运行时能力要求

需要 SHA-384/512 的插件使用协议 2，并明确声明所需算法：

```json
{
  "sdkVersion": 2,
  "requiredCapabilities": ["crypto.sha512"]
}
```

这是现有 manifest 的两个字段，其他必填字段照常保留。`crypto.sha384` / `crypto.sha512` 分别要求对应算法的文本 digest 与 HMAC；另有 `crypto.randombytes`、`crypto.hkdf.sha256`、`crypto.rsa.pkcs1v15.sha256`、`crypto.aes.gcm`、`crypto.chacha20poly1305`、`crypto.bytes`、`crypto.ecdsa.p256.sha256` 和 `crypto.pbkdf2.sha256`。每个名称对应明确的原语与大小/编码合同，未知能力、重复名称、非法格式和过长列表都会失败；不包括 OAuth 或多阶段请求。

只有添加可选字段无法保护旧宿主，因为它们会忽略不认识的 JSON key。因此非空声明必须配合 `sdkVersion: 2`，旧宿主由原有版本检查拒绝安装；新宿主在安装及每次执行前检查实际能力。协议 2 不改变两个函数入口、参数、结果、网络权限或信任语义。协议 1 包与没有能力声明的旧 manifest 继续兼容。详见[兼容性合同](docs/COMPATIBILITY.md)。

## 宿主 ABI 与秘密信息

`config` 只含普通字段，`secrets` 含声明为 `secret` 的字段；已提供的值均为字符串，可选字段可能缺失（类型为 `string | undefined`）。`file` 只含名称、大小、MIME、SHA-256 和 MD5；宿主对实际上传字节流式计算摘要。插件不能读取文件内容或路径。`file.name` 是渲染后的上传 basename，扩展名对应处理后的实际格式；原始显示名由宿主另存。`objectKey` 是入队时固定的未编码对象键，协议编码由插件完成。

插件用 `fileSaveCapability` 声明 `serverAssigned`（默认）、`filename` 或 `objectKey`。后两者必须同时要求协议 2 与 `upload.naming`，分别支持文件名或完整对象路径；不保证任意服务的 URL 可以控制。具体传值、编码和旧任务规则见[文件保存合同](docs/FILE-SAVING.md)。

secret 字段的 `credentialRole` 可以是 `identifier`（访问 ID、Client ID）或 `secret`（密钥、令牌）。它是原生表单展示提示；两者仍只交给 `ctx.secrets`，不改变存储/同步或授予新能力。新插件应明确标注角色，不能将真正的秘密标为可读标识符。旧 ABI 1 manifest 仍可省略此属性。

`text` / `secret` 可声明 `multiline: true`，并要求协议 2 的 `config.multiline`。它选择原生多行编辑器，保存时保留原始空格和换行；不会改变字段属于 `config` 还是 `secrets`。PEM 应使用多行 `secret`，普通多行文本从 `ctx.config` 直接读取；单行 `field` / `secret` helper 仍拒绝控制字符。省略、null 或 false 保留单行行为，choice / toggle 不能声明布尔 `multiline`。完整示例与旧宿主拒绝规则见[多行配置字段](docs/MULTILINE.md)。

`body.kind = file` 上传原文件；`multipart` 由宿主流式构造字段与二进制文件，生成 boundary 和 Content-Type；`json-base64` 由宿主将文件字节编码为标准 Base64 写入指定 JSON 字段并与其余 `fields` 一起发送（未指定时自动设置 `Content-Type: application/json`）。支持嵌套目录的 WebDAV 插件还可通过可选 `preflight`（最多 16 步 `MKCOL`）在主传输前依次建目录。插件不能手写 multipart Content-Type 或注入任意本地文件。需要远端删除的插件可声明协议 2 能力 `object.delete` 并导出同步 `prepareDelete(ctx)` / `finishDelete(ctx)`（[合同](docs/OBJECT-DELETE.md)）。ABI 1 仍没有分块会话、OAuth 获取/刷新、进度回调或 Promise 入口。取消、进度、网络与任务持久化由宿主管理。

`expiresAt` 是最晚启动新传输的 Unix 秒。明确重试时宿主刷新任务时钟再准备请求；恢复已完成传输时则把原 checkpoint 的 `prepared`、文件信息、时钟交给 `finishUpload`，不会重新签名。`idempotent` 表示相同字节与对象键可重试，不保证版本桶不会产生额外版本。不能确认结果的非幂等请求不应自动重传。

原生桥保持原有位置参数：

```js
uPic.crypto.digest('sha256', text, 'hex');
uPic.crypto.hmac('sha256', key, message, 'hex', 'utf8');
uPic.crypto.base64(text);
```

当前宿主支持算法 `sha512`、`sha384`、`sha256`、`sha1`、`md5`；输出 `hex` 或 `base64`。SHA-384/512 是与 SDK 0.3.0 同轮加入的宿主能力，旧协议 1 宿主不保证支持；作者现在应使用协议 2 + 对应 `requiredCapabilities` 门禁。十个官方插件仍只使用原有算法。文本/消息采用 UTF-8。HMAC 的 `keyEncoding` 为 `utf8`、`hex` 或 `base64`，后两者先解码为原始字节。SDK 包装可明确区分：

```js
hmac({ algorithm: 'sha256', key: derivedHex, keyEncoding: 'hex', message });
hmac({ algorithm: 'sha1', key: hexText, keyEncoding: 'utf8', message });
```

`PreparedUpload` 中的 headers、multipart fields 和签名是敏感临时数据，不记录到日志或同步历史。服务端正文与错误字段也可能回显凭据；插件只抛固定说明，不直接呈现这些内容。SDK 的 URL 校验不能替代宿主对 `allowedHosts`、`endpointFields`、重定向及每次执行的权限检查。

## 构建、检查与打包

使用 Node 22.13+（22 LTS）或 Node 24+，先安装 lockfile 锁定的开发工具。网络依赖只在开发/CI 安装阶段需要。

```sh
npm --prefix PluginSDK ci
npm --prefix PluginSDK run build
npm --prefix PluginSDK run check
python3 PluginSDK/tests/reference-vectors.py
npm --prefix PluginSDK run package
```

`check` 依次检查 JSDoc 类型、产物是否过期、协议/发布/构建回归。构建测试还验证各包没有其他服务的代码、未使用工具被移除、模块依赖不可跨插件、两个 ABI globals、不同绝对目录构建及 ZIP 字节一致。Node VM 中不注入 Node、DOM、URL、fetch 或定时器；这不替代 QuickJS、URLSession 和实际云端验证。

第三方开发不需要克隆 `gee1k/uPic`、复制官方目录或写仓库相对 SDK 导入。在独立工程中直接从 npm 安装 `@upic/plugin-sdk` 与 TypeScript，构建打包后直接把 `.upicplugin` 上传到 **GitHub Releases**（或 Cloudflare R2 / CDN）；如需支持自动检查更新，可在 `manifest.json` 填写 HTTPS `updateURL`，再用 `upic-plugin-update generate` 生成明文 `{ id, version, packageURL, sha256 }` JSON（无需维护任何签名密钥，完整步骤见[模板说明](template/README.md)与[更新发布](docs/UPDATES.md)）：

```sh
npm init -y
npm install --save-dev @upic/plugin-sdk typescript@7.0.2
npx --no-install tsc --project tsconfig.json
npx --no-install upic-plugin-build --plugin .
npx --no-install upic-plugin-build --plugin . --check
npx --no-install upic-plugin-package --plugin . --out ./dist
npx --no-install upic-plugin-update --help
```

安装包内含 `template/` 与 `examples/` 作为起步参考。第三方插件可通过社区扩展仓库与插件注册表 [gee1k/uPic-Plugins](https://github.com/gee1k/uPic-Plugins) 发布、索引与分享。若在 `gee1k/uPic` 源码仓库内联调未发布的 SDK，也可直接调用仓库脚本：

```sh
node PluginSDK/scripts/build.mjs --plugin /path/to/my-plugin
node PluginSDK/scripts/build.mjs --plugin /path/to/my-plugin --check
node PluginSDK/scripts/package.mjs --plugin /path/to/my-plugin --out /path/to/releases
node PluginSDK/scripts/update-metadata.mjs --help
```

单插件命令只处理指定目录。省略 `--plugin` 则处理源码仓库中的官方集合；tarball 不含这个兄弟目录，独立作者必须传 `--plugin`。上方 `npm run check` / Python 命令也仅用于源码仓库，不能在已安装的 `node_modules` 包中运行完整测试。示例复用、运行环境和平台边界见[独立工程说明](docs/COMPATIBILITY.md#独立工程与平台边界)。`package` 先重新构建，输出 ZIP 包含根目录 `manifest.json`、`plugin.js` 及可选声明的 `locales/*.json`；固定时间戳、文件顺序、ZIP STORE 编码保证同输入同字节。输出的 `catalog.json` 只是本地校验清单，不是已部署的 `updateURL` 元数据。

同路径已有完全相同的 ZIP 时可重复打包；同 ID/version 但字节不同则默认拒绝，提示增加 `manifest.version`。只为尚未发布的本地开发产物提供 `--overwrite`；它不会让宿主 catalog 接受同版本异内容，也不能覆盖已经部署的发行规则。`upic-plugin-update generate` 默认也拒绝覆盖已有元数据文件，仅在显式传入 `--force` 时覆盖本地文件。成功输出通过同目录临时文件及原子链接/替换写入，失败不会把半个 ZIP 留在最终路径。

构建和打包都校验 manifest 的字段类型。`defaultValue` 包括 toggle 的默认值均为字符串（例如 `"true"`），不能写 JSON 布尔值；`placeholder` / `help` 为字符串，choice `options` 是最多 100 个 `{value:string,label:string}`。不兼容值会报告具体字段路径，不会生成看似成功、宿主却无法解码的包。

构建与打包 CLI 的失败诊断保留字段路径或实际源码相对文件名、行列号，不打印 JSON 原文、源码行或异常堆栈。JSON 语法错误在 Node 提供位置时显示 `manifest.json:行:列`；模块语法错误指向作者的 `.mjs` 文件。没有可安全展示的内部诊断时给出固定提示；CLI 错误不应成为输入值或凭据的日志副本。

## 版本与发布

App、SDK、每个插件分别管理版本。十个官方插件当前均为 `1.0.0`（均使用协议 `2` 与 `metadata.localization`，官方更新源位于 `https://plugins.upic.svend.cc/updates/<id>.json`）。既有旧版本 ZIP 原字节保留，固定旧版本的任务继续使用旧包。构建器保留协议 1 的 0.3.0 生成格式与 banner；这是稳定输出格式，不是对当前开发工具版本的查询。新协议 2 输出注明协议 2 及原有 hook ABI 1。

已安装版本不可原地换内容；增加能力声明或改变产物时，由发布者增加受影响插件的版本，既有任务继续引用旧版本。无需用户单独更新 SDK。SDK 0.3.0 的 `urlBase64` 在保留合法输入 padding 结果的同时，开始拒绝非法字母、缺失 padding 与非零尾位；需要无 padding 的输入时，明确使用 `convertBytes` 的 `from: 'base64url'`。

构建、打包和更新元数据生成都不执行网络发布，也不需要管理任何签名私钥。没有真实更新服务时不填虚构的 `updateURL`。HTTPS + SHA-256 更新元数据与 GitHub Releases / R2 发布步骤见[更新发布](docs/UPDATES.md)，协议依据与边界见[协议说明](docs/PROTOCOLS.md)。

SDK 0.5.0 新增有明确大小上限的 `randomBytes` 与 `hkdfSHA256`，分别要求协议 2 的 `crypto.randombytes` / `crypto.hkdf.sha256`。原生与 SDK 都独立校验编码和参数；详见[安全随机字节与 HKDF](docs/KEY-MATERIAL.md)。官方 0.1.4 内容保持不变。

SDK 0.6.0 增加固定算法 `rsaSign`；原生采用 Apple SwiftASN1 1.7.3 + Security，严格 PEM/DER 与大小检查。它不构造 JWT、HTTP canonical request 或 OAuth 流程。

SDK 0.7.0 增加基于 CryptoKit 的 AES-GCM / ChaCha20-Poly1305 小数据 seal/open，认证成功后才返回明文。它们不暴露文件字节、不改变上传请求体，也不提供业务加密协议。

SDK 0.7.1 修复 npm / npx 安装后的 bin 符号链接入口识别，完善 manifest 字段校验与多行 PEM 示例；没有新增宿主加密能力或改变现有公共 helper 行为。

SDK 0.8.0 为 text / secret 字段增加显式多行声明及 `config.multiline` 能力门禁。RSA 示例升级到 0.2.0，明确声明多行私钥；未新增字段种类、加密原语或上传协议。

SDK 0.9.0 增加纯 SDK 的 `decodeUTF8`，完善结果 URL 的端口和 8192 UTF-8 字节限制，以及本地包的同版不可变护栏。AEAD 仍返回编码字节，作者显式解码后再解析 JSON；无新 crypto 能力或 ABI 变化。官方源码按正常版本升级至 0.1.5，旧 ZIP 保留。

SDK 0.10.0 增加 `digestBytes` / `hmacBytes`，要求协议 2 的 `crypto.bytes`，处理最多 32 KiB 的明确编码元数据。旧文本接口不变；新能力不提供文件字节或流式访问。详见[二进制摘要与 HMAC](docs/BINARY-CRYPTO.md)及 [binary-metadata 示例](examples/binary-metadata/plugin.mjs)。官方 0.1.4 / 0.1.5 工件保持原字节，本轮不发布 npm。

SDK 0.11.0 增加 `ecdsaP256Sign` / `ecdsaP256Verify`，固定 P-256/SHA-256，严格单 PEM，显式 DER/P1363 与独立外层编码；[合同与互操作验证](docs/ECDSA.md)。它们不构造服务协议，官方 0.1.4/0.1.5 工件保持原字节。

SDK 0.12.0 增加密码派生 `pbkdf2SHA256`，固定 CommonCrypto PBKDF2-HMAC-SHA256，必须明确 salt/迭代次数，并限制迭代次数与输出块数的乘积；[合同与示例](docs/PBKDF2.md)。原来的 HKDF 不变，官方工件不变。

SDK 0.13.0 增加文件保存能力声明与 `upload.naming` 兼容性门槛。宿主传入固定的上传 basename / objectKey，插件继续负责服务协议与路径编码；[合同](docs/FILE-SAVING.md)。四个官方对象存储包独立升级，旧 ZIP 保留。

SDK 0.14.0 增加插件自己的静态语言目录、`metadata.localization` 门槛与构建/ZIP 校验（[合同](docs/LOCALIZATION.md)），并开始通过 npm 公开分发 `@upic/plugin-sdk`。语言文件属于插件版本内容，内联默认文案与旧包继续保留。

SDK 0.15.0 简化插件更新发布流程：移除 `updatePublicKey`、`UPicSignedPluginUpdate` 与 Ed25519 更新签名层，全面改用轻量的明文 HTTPS + SHA-256 更新元数据（`{ id, version, packageURL, sha256 }`，直接兼容 GitHub Releases 与 R2/CDN），并以 `upic-plugin-update`（`generate` / `verify`）替代旧的 `upic-plugin-sign` CLI。

SDK 0.15.1 将内置 `template/` 升级至协议 `2` 与双语 `metadata.localization` 目录（附带现成的 `package.json` 及字段帮助文案），并补全 `responseBody` / `deleteJSONResponse` 与 `json-base64` 文档说明；运行时 API 与协议合同不变。

## 许可

SDK 按 [Apache License 2.0](LICENSE) 提供；npm tarball 包含完整许可证和生成的类型声明。SDK 包不分发原生 QuickJS、SwiftASN1 或 KeyboardShortcuts；应用所用原生依赖的声明在仓库的 `Config/ThirdPartyNotices.txt` 中单独维护。
