# 通用工具参考

所有工具均位于 `src/*.mjs` 并附带严格 TypeScript/JSDoc 声明，仅处理内存元数据、编码与宿主加密原语。服务商签名串、字段排序与业务成功判断由各插件自行实现。

## HTTP 与 JSON 响应

- **`expectStatus(response, { statuses?, label? })`**：默认检查 `200–299`，也可传精确列表（如 `{ statuses: [201] }`）。错误消息仅包含 `label` 与数字状态码，不回显服务端正文。
- **`jsonResponse(response, options?)` / `jsonObject(value, label?)`**：校验状态并解析顶层或嵌套 JSON 对象，返回 `Record<string, unknown>`；拒绝数组、null、原始值与非法 JSON，不泄露解析器正文摘录。
- **`responseBody(response)`**：统一读取上传响应（`body`）或删除响应（`bodyText`）原始文本，缺失时返回 `''`。
- **`deleteJSONResponse(response, options?)`**：针对 `object.delete` 响应执行状态校验与顶层 JSON 对象解析（见 [OBJECT-DELETE.md](OBJECT-DELETE.md)）。
- **`responseHeader(response, name)`**：大小写不敏感读取单个原始响应头；缺失返回 `undefined`，大小写重复变体一律拒绝。

```js
import { jsonObject, jsonResponse, resultURL } from '@upic/plugin-sdk';

const payload = jsonResponse(ctx.response, { statuses: [201], label: 'My Service' });
if (payload.success !== true) throw new Error('My Service did not confirm the upload');
const file = jsonObject(payload.file, 'My Service');
if (typeof file.id !== 'string' || !file.id) throw new Error('My Service returned an invalid file ID');
return { url: resultURL(file.url), remoteID: file.id };
```

> `label` 必须为作者编写的固定公开文案，不得传入服务端响应内容或凭据。

## 字节编码与 UTF-8

`convertBytes(value, { from, to, padding? })` 在 `hex`、`base64`、`base64url` 间做严格转换（依据 [RFC 4648](https://www.rfc-editor.org/rfc/rfc4648.html#section-3.5)）：

| 编码 | 规则 |
| --- | --- |
| `hex` | 输入允许大小写偶数字节；输出小写、无 `0x` 前缀；不可传 `padding` |
| `base64` | 标准 `+/` 字母表，输入要求规范 `=` 补位且尾位为零；输出默认带 `=`（可用 `padding: false` 关闭） |
| `base64url` | `-_` 字母表，输入接受规范有/无补位；输出默认无 `=`（可用 `padding: true` 开启） |

```js
import { base64, convertBytes, digest, hmac } from '@upic/plugin-sdk';

const digestURL = convertBytes(digest('sha256', message), { from: 'hex', to: 'base64url' });
const decodedKey = convertBytes(encodedURLKey, { from: 'base64url', to: 'hex' });
const signature = hmac({ algorithm: 'sha256', key: decodedKey, keyEncoding: 'hex', message });
const textURL = convertBytes(base64('照片'), { from: 'base64', to: 'base64url' });
```

- `hexBase64(hex)` / `urlBase64(base64)` 为便捷包装，其中 `urlBase64` 保留 `=` 补位（用于七牛等协议）。
- **`decodeUTF8(value, { encoding })`**：严格解码最多 **32768 字节** 的 `hex` / `base64` / `base64url` 字节为 UTF-8 文本；拒绝孤立代理、过长或截断序列（不用 U+FFFD 替换），保留 BOM、NUL 与空白。示例见 [examples/aead-metadata/plugin.mjs](../examples/aead-metadata/plugin.mjs)。

## Query、URL 与请求体

- **`queryString(entries)`**：将 `[key, value]` 数组按 RFC 3986 编码并保留原顺序、重复键与空值（不含前导 `?`，空格编为 `%20`，`+` 编为 `%2B`）。
- **`endpoint(base)` / `target(base, key)`**：解析 HTTP 或 HTTPS 基址并拼接对象键。服务要求 HTTPS 时可传入 `{ allowHTTP: false }`。拒绝基址中的 `%2F`、`%5C` 与 `\`（字面 `%252F` 保留）。
- **`resultURL(value)`**：校验最终公开 HTTP 或 HTTPS 链接（无凭据/空白/反斜杠、端口 `1–65535`、最多 8192 UTF-8 字节），原样保留签名查询参数。
- **上传请求体（`body.kind`）**：支持 `file`（原文件流）、`multipart`（含单文件的流式表单）与 `json-base64`（宿主将文件编码为标准 Base64 写入指定 JSON 字段并与 `fields` 合并发送，未指定时自动设置 `Content-Type: application/json`）。

## 加密原语总览

宿主通过系统 CryptoKit / Security / CommonCrypto 提供原生加密原语：

| 能力 | 接口与范围 |
| --- | --- |
| 文本摘要 / HMAC | `digest` / `hmac`：支持 `sha256`、`sha1`、`md5`（基础），以及 `sha384`、`sha512`（需声明对应能力）；`keyEncoding` 支持 `utf8`、`hex`、`base64`；输出 `hex` 或 `base64` |
| 文件摘要 | `ctx.file.sha256` / `ctx.file.md5` 由宿主流式计算，插件不可直接读文件字节 |
| 二进制摘要 / HMAC | `digestBytes` / `hmacBytes`（`crypto.bytes`，最多 32 KiB，[BINARY-CRYPTO.md](BINARY-CRYPTO.md)） |
| 随机数 / HKDF | `randomBytes` / `hkdfSHA256`（`crypto.randombytes` / `crypto.hkdf.sha256`，[KEY-MATERIAL.md](KEY-MATERIAL.md)） |
| RSA 签名 | `rsaSign`：PKCS#1 v1.5 / SHA-256，2048–4096 位未加密 PEM（[RSA.md](RSA.md)） |
| ECDSA P-256 | `ecdsaP256Sign` / `ecdsaP256Verify`：DER / P1363（[ECDSA.md](ECDSA.md)） |
| 密码派生 | `pbkdf2SHA256`：PBKDF2-HMAC-SHA256（[PBKDF2.md](PBKDF2.md)） |
| 小数据 AEAD | `aesGCMSeal/Open` / `chachaPolySeal/Open`（[AEAD.md](AEAD.md)） |

> 未提供：RSA-PSS、其他 ECDSA 曲线、AES-CBC / XChaCha20、JWK、密钥生成、OAuth 刷新或多阶段分块上传会话。
