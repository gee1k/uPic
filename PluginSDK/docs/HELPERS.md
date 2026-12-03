# 通用工具合同

SDK 0.15.x。函数实现与 JSDoc 在 `src/*.mjs`，由严格 TypeScript `checkJs` 检查。以下工具只处理已有内存数据、编码和宿主加密原语，不添加网络、文件、定时器或多阶段上传能力。服务商字段、签名排序、业务成功条件和凭证生命周期仍由插件决定。

## HTTP 与 JSON 响应

`expectStatus(response, { statuses?, label? })` 默认接受 200–299，也可传精确集合，例如 `{ statuses: [201] }`。它不证明上传业务成功；服务在 HTTP 200 中返回错误对象时，插件必须拒绝。非法 HTTP 状态或空的期望集合会报错。

`jsonResponse` 在相同状态检查后解析 JSON，要求顶层为对象；返回 `Record<string, unknown>`，不把未知响应强制转换成预期类型。`jsonObject` 对嵌套值做同样的对象检查。数组、null、原始值和非法 JSON 都失败；JSON parser 可能包含正文摘录，因此它的原始异常不会被转交用户。

```js
import { jsonObject, jsonResponse, resultURL } from '@upic/plugin-sdk';

const payload = jsonResponse(ctx.response, { statuses: [201], label: 'My service' });
if (payload.success !== true) throw new Error('My service did not confirm the upload');
const file = jsonObject(payload.file, 'My service');
if (typeof file.id !== 'string' || !file.id) throw new Error('My service returned an invalid file ID');
return { url: resultURL(file.url), remoteID: file.id };
```

`label` 必须是作者提供的固定公开文案，不能使用响应中的错误内容或密钥。SDK 不检查某个服务的 `code` / `success`，不解释 XML，也不自动校验返回 key 是否与上传对象一致。对于非 JSON 协议，先调用 `expectStatus`，再在插件内按协议解析。

`responseBody(response)` 统一读取上传响应（`body`）或 `object.delete` 删除响应（`bodyText`）的原始正文文本，缺失时返回空字符串 `''`。`deleteJSONResponse(response, { statuses?, label? })` 针对 `object.delete` 响应执行与 `jsonResponse` 相同的 HTTP 状态检查与顶层 JSON 对象解析（读取 `bodyText` 或 `body`），同样不回显服务端正文或解析器摘录；删除是否成功仍由插件按服务协议确认（见[远端对象删除合同](OBJECT-DELETE.md)）。

`responseHeader(response, name)` 忽略字段名大小写，返回未裁剪、未拆分的字符串。缺失返回 `undefined`，明确空值仍是 `''`；相同名称的大小写变体同时出现则拒绝，即使值相同。该工具遵循 [HTTP 字段名大小写不敏感的规则](https://www.rfc-editor.org/rfc/rfc9110.html#section-5.1)，不擅自合并字段。宿主 HTTP 库可能已合并重复字段，SDK 不能恢复原始多行结构；它不解析 Set-Cookie、不解析 ETag 语法、不把 Location 自动改成可访问地址。

## 字节编码

`convertBytes(value, { from, to, padding? })` 只支持 `hex`、`base64`、`base64url`。它转换同一串字节的文字表示，不会把字节按 UTF-8 重新解释，也不能读取上传文件内容。

| 项目 | 语义 |
| --- | --- |
| Hex 输入/输出 | 输入允许大小写，但必须为完整偶数字节；输出小写，没有 `0x` 前缀 |
| Base64 输入 | 标准 `+/` 字母表，要求正确 padding；不接受空白、混合字母表或非零尾位 |
| Base64URL 输入 | URL-safe `-_` 字母表，允许规范的带 padding 或不带 padding 形式 |
| Base64 输出 | 默认带 `=`；可明确指定 `padding: false` |
| Base64URL 输出 | 默认不带 `=`；需要时指定 `padding: true` |
| 空值 | 三种编码都允许空串，表示 0 字节 |
| Hex 的 padding | 不适用；明确传入 padding 参数会报错 |

例如 `Zh==` 能被某些宽松解码器当作 `Zg==`，但非有效数据位不为零；本 SDK 拒绝这种歧义表示。规则与固定向量依据 [RFC 4648](https://www.rfc-editor.org/rfc/rfc4648.html#section-3.5)。

```js
import { base64, convertBytes, digest, hmac } from '@upic/plugin-sdk';

// 消息仍是 UTF-8；转换的是摘要字节，不是十六进制字符本身。
const digestURL = convertBytes(digest('sha256', message), { from: 'hex', to: 'base64url' });
const decodedKey = convertBytes(encodedURLKey, { from: 'base64url', to: 'hex' });
const signature = hmac({ algorithm: 'sha256', key: decodedKey, keyEncoding: 'hex', message });
const textURL = convertBytes(base64('照片'), { from: 'base64', to: 'base64url' });
```

兼容 helper `hexBase64` 与 `urlBase64` 保留合法输入的原有输出，后者始终保留 padding，以免破坏七牛协议。0.3.0 起 `urlBase64` 同样拒绝非法 Base64；无 padding 输入请显式使用 `from: 'base64url'`。

`decodeUTF8(value, { encoding })` 是独立的显式文本转换。encoding 为 `hex` / `base64` / `base64url`，沿用相同严格字节规则。它在分配前限制输入字符数（hex 最多 65536、Base64 两种形式最多 43692），解码后限制 **32768 字节**。UTF-8 解码由 ECMAScript 的严格 URI 解码能力完成，不依赖 Node、DOM 或新增宿主原语；截断、过长编码、代理码点和超出 U+10FFFF 的序列均拒绝，不用 U+FFFD 替换。

BOM 保留为 U+FEFF，NUL、首尾空白和换行也原样保留；该函数不自动修正 JSON。比如带 BOM 的文本交给 `JSON.parse` 会失败，作者必须按自己协议决定是否允许 BOM，不能为了让 JSON 通过而偷偷删除字节。此行为对应 [Encoding Standard 的严格错误模式](https://encoding.spec.whatwg.org/#interface-textdecoder) 与保留 BOM 的选择。AEAD → UTF-8 → JSON 的完整可编译示例见 [aead-metadata](../examples/aead-metadata/plugin.mjs)。

## Query 参数

`queryString(entries)` 接收解码后的字符串二元组数组，保留原顺序、重复名称与空值，输出不含前导 `?`。字符串以 RFC 3986 编码；空格是 `%20`，加号是 `%2B`。不把 `undefined`、null 或数字隐式变成字符串，也不删掉空值。

```js
queryString([['tag', 'one'], ['tag', 'two'], ['name', '照片 +%.png']]);
// tag=one&tag=two&name=%E7%85%A7%E7%89%87%20%2B%25.png
```

插件负责选择参数、排序和与 URL 组合。不同服务签名顺序不同，SDK 不把此函数命名为 canonical query，也不把现有签名 query 重新编码。它不增加 `application/x-www-form-urlencoded` 请求体：宿主上传请求体支持原文件（`file`）、包含单个文件的 `multipart`，以及将文件字节编码为标准 Base64 写入指定 JSON 字段并与其余 `fields` 合并发送的 `json-base64`（未显式指定请求头时自动设置 `Content-Type: application/json`）。

`resultURL(value)` 要求 HTTPS、无凭据/空白/反斜杠，端口为 1–65535，长度最多 8192 UTF-8 字节；保留原始路径和签名 query 字节。该范围与宿主共享向量核对，含显式端口溢出和 Unicode 字节边界。宿主允许的部分旧 HTTP 结果仍不属于此 HTTPS helper 的合同，原生最终校验不会被替代。

## 随机字节与 HKDF

SDK 0.5.0 新增 `randomBytes(options?)` 与 `hkdfSHA256(options)`，使用原生 Security/CryptoKit、显式编码及协议 2 能力门禁。输入、输出、错误、同步执行上限和 RFC 向量见[完整合同](KEY-MATERIAL.md)。HKDF 是密钥派生，不是密码加固；没有文件字节访问或文件加密上传。

## 小数据 AEAD

SDK 0.7.0 新增 `aesGCMSeal/Open` 与 `chachaPolySeal/Open`，均使用原生 CryptoKit。默认生成 12 字节安全随机 nonce，认证 tag 固定 16 字节，数据/AAD 各限 32 KiB；返回独立字段而非隐式 combined 字符串。Open 在认证成功后只返回明确编码的原始字节。详见[AEAD 合同](AEAD.md)。

## 加密原语与服务需求

当前宿主以 CryptoKit / Security / CommonCrypto 提供以下原语（PBKDF2 使用 CommonCrypto）。SDK 不实现密码算法，也不导入服务商签名库。

| 能力 | 当前支持 |
| --- | --- |
| digest / HMAC 算法 | SHA-512、SHA-384、SHA-256、SHA-1、MD5 |
| 二进制 digest / HMAC | `digestBytes` / `hmacBytes`，明确输入编码、每项最多 32 KiB；协议 2 `crypto.bytes`，[完整合同](BINARY-CRYPTO.md) |
| message | UTF-8 文本，可为空，包含 NUL 也按真实 UTF-8 字节处理 |
| HMAC key | `utf8` 文本，或 `hex` / `base64` 解码得到的原始字节 |
| 输出 | 小写 `hex` 或带 padding 的 `base64`；Base64URL 用独立编码工具转换 |
| 文件摘要 | `ctx.file.sha256` / `ctx.file.md5` 是宿主对实际文件字节的流式结果；不通过 JS 重新读文件 |
| P-256 签名/验签 | SDK 0.11.0 的 `ecdsaP256Sign` / `ecdsaP256Verify`：固定 SHA-256，DER/P1363 与外层编码独立；[完整合同](ECDSA.md) |
| 密码派生 | SDK 0.12.0 的 `pbkdf2SHA256`：固定 HMAC-SHA256，明确参数和单次计算预算；[完整合同](PBKDF2.md) |
| RSA 签名 | SDK 0.6.0 的 `rsaSign`：固定 PKCS#1 v1.5/SHA-256、严格未加密 RSA PEM、2048–4096 位；[完整合同](RSA.md) |
| AEAD | AES-GCM / IETF ChaCha20-Poly1305，小数据加密与认证解密；[完整合同](AEAD.md) |
| 未提供 | RSA-PSS、其他 ECDSA 曲线/摘要、AES-CBC/XChaCha20、JWK、密钥生成、OAuth 获取/刷新、多阶段请求 |

HMAC 的 `hex` key 必须由完整的 ASCII 十六进制字节组成，允许大小写和空串；符号、空白、`0x` 前缀和不完整字节均拒绝。`+1` / `-0` 不是十六进制字节，不会按带符号整数解析成另一把密钥。原生边界拒绝时只返回固定错误，不包含输入 key。

SHA-384/512 与 SDK 0.3.0 同轮加入；SDK 0.4.0 增加[协议 2 的能力门禁](COMPATIBILITY.md)。需要这些算法的插件应使用 `sdkVersion: 2` 和对应 `requiredCapabilities`，以便旧宿主拒绝新版协议、新宿主核验实际能力。两种协议的 hook 调用形状相同。十个官方插件（`1.0.0`）均已使用协议 2（按需启用命名、本地化、多行配置或远端删除能力），但加密方面仍只用原有基础算法。

| 官方签名规则举例 | 所需能力与当前边界 |
| --- | --- |
| [Azure Shared Key](https://learn.microsoft.com/en-us/rest/api/storageservices/authorize-with-shared-key) | HMAC-SHA256、Base64 key 与结果已有支持；Azure 的签名串和头排序仍应在 Azure 插件中实现 |
| [Cloudinary 签名](https://cloudinary.com/documentation/authentication_signatures) | SHA-1/SHA-256 文本摘要已有支持；参数拼接规则由插件决定 |
| [Uploadcare token](https://uploadcare.com/docs/api/upload/authentication/) | SHA-256 派生原始 key、HS256 和 Base64URL 可由现有原语组合；SDK 不提供 JWT 业务 claims 或期限策略 |
| [OCI 原生请求](https://docs.oracle.com/en-us/iaas/Content/API/Concepts/signingrequests.htm) | 固定 RSA-SHA256 原语已提供；OCI 请求头/签名串仍应在插件中实现，没有因此宣称已提供 OCI 插件或真实服务验收 |

这些仅是能力对照，不代表提供了相应官方插件或完成真实服务上传验收。旧协议所需 SHA-1/MD5 保留为兼容能力，不替插件选择协议。

## 验证

Node 测试以独立 Buffer/crypto 实现核对编码及原语，用 RFC 4648 固定向量覆盖字节转换。`tests/fixtures/crypto-vectors.json` 保存 14 组 SHA-384/512 摘要与 HMAC 结果，独立 Python 标准库复算并核对 [RFC 4231](https://www.rfc-editor.org/rfc/rfc4231.html) 两组 HMAC 向量；另覆盖空值、Unicode/NUL、二进制密钥和 127/128/129 字节边界。

Swift 的 `PluginCryptoExtendedTests` 对同一独立 fixture 验证 CryptoKit，另外经过真实 QuickJS→C→Swift 桥验证长密钥与 Unicode/NUL。标准库、Node VM、Swift 桥和实际服务 HTTP 是不同层次；这些检查不替代真实服务联调。
