# 二进制摘要和 HMAC

SDK 0.10.0 提供 `digestBytes` 与 `hmacBytes`。它们处理已经在插件内存中的小数据，明确解码输入后计算摘要或 HMAC。不会读取文件、持久化密钥、发起请求或生成服务商签名协议。

```json
{ "sdkVersion": 2, "requiredCapabilities": ["crypto.bytes"] }
```

将这两个字段合并到完整 manifest。能力 `crypto.bytes` 包含这两个入口的 SHA-512、SHA-384、SHA-256、SHA-1、MD5 五种算法；仅使用此能力中的 SHA-384/512 时，不需要再要求文本接口的 `crypto.sha384` / `crypto.sha512`。未实现该能力的宿主会拒绝安装或执行此声明。协议 1 不接受非空能力声明。能力是兼容性合同，不增加文件、网络或密钥读取权限。

## 接口与编码

```js
import { digestBytes, hmacBytes } from '@upic/plugin-sdk';

const data = { value: 'AP+A3Q==', encoding: 'base64' }; // 00 ff 80 dd
const digest = digestBytes({ algorithm: 'sha256', data });
const signature = hmacBytes({
  algorithm: 'sha256',
  key: { value: 'aabbccdd', encoding: 'hex' }, // 仅演示编码，不是安全密钥建议
  message: data,
  encoding: 'base64url',
});
```

`algorithm` 必填，使用上述小写名称；新接口不接受 `SHA-256` 等别名。`data`、`key`、`message` 使用统一的 `{ value, encoding }` 对象，编码必须明确指定：

| 输入编码 | 规则 |
| --- | --- |
| `utf8` | 原样编码 Unicode 文本；保留 NUL、空白和 BOM，拒绝孤立代理字符 |
| `hex` | 完整字节，接受大小写；拒绝奇数长度、符号、空白 |
| `base64` | 标准字母表、规范 `=` 补位、零尾部填充位；不忽略空白 |
| `base64url` | URL 安全字母表，接受规范有补位或无补位形式；不混用字母表 |

输出 `encoding` 默认 `hex`，也可为 `base64` 或 `base64url`。结果始终是字符串：小写十六进制、带补位的标准 Base64 或无补位的 Base64URL。不会自动解码 UTF-8，也不会返回密钥句柄。

每个输入独立限制为 **32768 个解码后字节**。SDK 与宿主都会检查编码长度、解码大小和选项；计算之前完成验证。空输入合法，空 HMAC 密钥也符合数学定义，但不能提供密钥保密性。未知字段、显式 `null`、畸形编码和超限输入都抛出错误；错误文本不包含输入或密钥。

SHA-1/MD5 用于已有协议兼容，不应用于新的安全设计。HMAC 不用于密码加固，这两个函数也不提供签名验证或恒定时间比较。

## 与现有工具衔接

原有 `digest(algorithm, text, encoding)` 和 `hmac({ ..., message })` 继续对 **UTF-8 文本**计算；没有改变旧 ABI 或编码行为。对 Base64 字符串直接调用旧接口，计算的是字符的字节，不是 Base64 表示的数据。`decodeUTF8` 只能处理有效 UTF-8；对任意二进制数据不应先做文本转换。

```js
const authenticated = aesGCMOpen({ key, box, aad }); // 返回 Base64 编码字节
const fingerprint = digestBytes({
  algorithm: 'sha256',
  data: { value: authenticated, encoding: 'base64' },
});
```

使用 AES-GCM 时还需声明 `crypto.aes.gcm`。可编译的 [binary-metadata 示例](../examples/binary-metadata/plugin.mjs) 展示对宿主预计算文件摘要字节计算 HMAC，以及对 AES-GCM 认证后的非 UTF-8 元数据计算 SHA-256。示例是合成协议，不是任意云服务适配；原文件仍只由宿主上传。服务商请求规范化、认证规则、响应成功条件继续由插件负责。

## 验证

26 个共享固定向量覆盖五种算法、空值、Unicode/NUL、全部 256 种字节以及 [RFC 4231 第 3、4 例](https://www.rfc-editor.org/rfc/rfc4231.html#section-4.4) 的二进制 HMAC；独立 Node 和 Python 标准库核查答案。额外验证 32768/32769 字节边界、严格编码拒绝、原生 QuickJS 入口与错误脱敏。真实 CLI 生成 ZIP 后由 Catalog 安装、再由 QuickJS 执行示例；AES-GCM 密文来自独立 Node 实现，修改 AAD 必须拒绝。

这些是本机协议和运行时测试，不代表真实云服务上传验收。官方 `0.1.4` 归档包保持原字节，SDK 已通过 npm 公开分发（`@upic/plugin-sdk`）。
