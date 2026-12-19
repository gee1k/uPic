# RSA 签名（`crypto.rsa.pkcs1v15.sha256`）

`rsaSign({ privateKeyPEM, message, encoding? })` 通过 Apple Security 与 SwiftASN1 提供固定 **RSASSA-PKCS1-v1_5 + SHA-256** 签名原语（适用于 OCI、Google Cloud Storage 等需要 RSA 请求签名的协议）。

```json
{
  "minHostVersion": "2.1.3",
  "requiredCapabilities": ["crypto.rsa.pkcs1v15.sha256", "config.multiline"]
}
```

> `config.multiline` 仅在 manifest 中声明多行私钥字段时需要。

## 用法

```js
import { rsaSign } from '@upic/plugin-sdk';

const privateKeyPEM = ctx.secrets.privateKey;
if (typeof privateKeyPEM !== 'string' || privateKeyPEM.length === 0) {
  throw new Error('Private key is required');
}

const signature = rsaSign({
  privateKeyPEM,
  message: canonicalRequest,
  encoding: 'base64', // 默认带补位 base64；可选 hex 或 base64url
});
```

- 私钥 PEM 包含换行，必须直接从 `ctx.secrets` 读取（`secret()` 仅用于单行凭据），切勿写入普通配置、日志或错误消息。
- 完整示例见 [examples/rsa-metadata/plugin.mjs](../examples/rsa-metadata/plugin.mjs)。

## 输入规范

| 项目 | 支持范围 |
| --- | --- |
| 私钥 | 单个未加密 PEM，最多 16384 ASCII 字节，64 字符换行（LF / CRLF） |
| 容器格式 | PKCS#1 (`RSA PRIVATE KEY`, 两素数 v0) 或 PKCS#8 (`PRIVATE KEY`, OID `1.2.840.113549.1.1.1` + 显式 NULL) |
| 密钥位数 | `2048–4096` 位，严格 DER，奇数公开指数 ≥ 3 且可表示为 `UInt32` |
| 消息 | 原始 UTF-8 文本，最多 32768 字节，支持空串 |

拒绝加密 PEM、RSA-PSS、公钥/证书、EC 密钥、JWK、多个 PEM 文档及尾随 DER 字节；临时 `SecKey` 不写入系统钥匙串，失败仅返回固定脱敏错误。
