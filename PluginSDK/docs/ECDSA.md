# ECDSA P-256 签名与验签（`crypto.ecdsa.p256.sha256`）

`ecdsaP256Sign` 与 `ecdsaP256Verify` 通过 Apple CryptoKit 与 SwiftASN1 提供固定 **ECDSA / NIST P-256 / SHA-256** 签名与验签原语。

```json
{
  "minHostVersion": "2.1.3",
  "requiredCapabilities": ["crypto.ecdsa.p256.sha256", "config.multiline"]
}
```

> `config.multiline` 仅在配置多行 PEM 字段时需要。

## 用法

```js
import { ecdsaP256Sign, ecdsaP256Verify } from '@upic/plugin-sdk';

const signature = ecdsaP256Sign({
  privateKeyPEM,             // 直接从 ctx.secrets 读取多行 PEM（勿用单行 secret()）
  message: canonicalText,    // 原始 UTF-8 消息，内部自动执行一次 SHA-256
  signatureFormat: 'p1363',  // 必填：'der' 或 'p1363'
  encoding: 'base64url',     // 可选：默认 'base64'；另有 'hex'
});

const authentic = ecdsaP256Verify({
  publicKeyPEM,              // 来自可信配置
  message: canonicalText,
  signature,
  signatureFormat: 'p1363',
  encoding: 'base64url',     // 验签必填
});
if (!authentic) throw new Error('Signature verification failed');
```

- 验签返回原生布尔值 `boolean`：格式合法但签名不匹配返回 `false`；参数非法、格式畸形或密钥无效时抛出不含密钥与消息内容的错误。
- 完整示例见 [examples/ecdsa-metadata/plugin.mjs](../examples/ecdsa-metadata/plugin.mjs)。

## 格式与边界

| 项目 | 规范 |
| --- | --- |
| `signatureFormat: 'der'` | 严格 DER `SEQUENCE(INTEGER r, INTEGER s)`，8–72 字节 |
| `signatureFormat: 'p1363'` | 固定 64 字节 `r \|\| s`（两个 32 字节大端整数，对应 RFC 7518 §3.4） |
| `encoding` | `hex`（小写）、`base64`（带补位，签名默认）、`base64url`（输出无补位）；与 `signatureFormat` 独立 |
| PEM 文本 | 单个未加密文档，最多 16384 ASCII 字节，64 字符换行（LF / CRLF） |
| 私钥 | SEC1 (`EC PRIVATE KEY`, named P-256) 或 PKCS#8 (`PRIVATE KEY`, `id-ecPublicKey` + `prime256v1`) |
| 公钥 | SPKI (`PUBLIC KEY`, `id-ecPublicKey` + `prime256v1`, 65 字节未压缩点) |
| 消息 | 原始 UTF-8 文本，最多 32768 字节，支持空串 |

拒绝其他曲线（P-384 / P-521 / secp256k1）、压缩点、加密 PEM、证书与 JWK。验证向量覆盖 RFC 6979 A.2.5 与 OpenSSL 互操作用例。
