# 小数据 AEAD（AES-GCM / ChaCha20-Poly1305）

四个同步函数由 Apple CryptoKit 提供，用于插件内存中的小数据认证加解密（不读取上传文件字节）：

| 函数 | `requiredCapabilities` | 密钥长度 |
| --- | --- | --- |
| `aesGCMSeal(options)` / `aesGCMOpen(options)` | `crypto.aes.gcm` | 16、24 或 32 字节 |
| `chachaPolySeal(options)` / `chachaPolyOpen(options)` | `crypto.chacha20poly1305` | 32 字节（IETF 规范） |

```json
{
  "minHostVersion": "2.1.3",
  "requiredCapabilities": ["crypto.aes.gcm"]
}
```

## 用法

```js
import { aesGCMOpen, aesGCMSeal, decodeUTF8 } from '@upic/plugin-sdk';

const key = { value: configuredKey, encoding: 'base64' };
const aad = { value: 'example-service/metadata/v1', encoding: 'utf8' };
const box = aesGCMSeal({
  key,
  plaintext: { value: metadataJSON, encoding: 'utf8' },
  aad,
});
// box: { nonce, ciphertext, tag, encoding: 'base64' }
const plaintextBase64 = aesGCMOpen({ key, box, aad });
const text = decodeUTF8(plaintextBase64, { encoding: 'base64' });
```

完整可编译示例见 [examples/aead-metadata/plugin.mjs](../examples/aead-metadata/plugin.mjs)。

## 参数与上限

- Seal 接收 `{ key, plaintext, nonce?, aad?, encoding? }`；Open 接收 `{ key, box, aad?, encoding? }`。
- 字节输入使用 `{ value, encoding }`（严格 `utf8` / `hex` / `base64` / `base64url`）。

| 字段 | 规范 |
| --- | --- |
| `plaintext` / `ciphertext` | 最多 32768 解码字节，允许空串 |
| `aad` | 最多 32768 解码字节，省略为空字节（仅认证不加密，不包含在输出 `box` 中） |
| `nonce` | 固定 12 字节；Seal 省略时由系统 `SecRandomCopyBytes` 生成 |
| `tag` | 固定 16 字节（不支持截短） |
| `encoding` | 默认带补位 `base64`；可选小写 `hex` 或无补位 `base64url` |
| `box` | 必须精确包含 `{ nonce, ciphertext, tag, encoding }` |

- 显式传入 `nonce` 时，插件须保证同一密钥下永不复用 `nonce`；完成阶段应直接复用 `ctx.prepared`。
- 任意参数或认证失败均抛出固定错误，不返回部分明文。Open 返回编码字节，需文本时显式调用 `decodeUTF8`。

固定测试向量来自 NIST GCMVS 与 RFC 8439 §2.8.2 / Appendix A.5。
