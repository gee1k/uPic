# PBKDF2-HMAC-SHA256 密码派生（`crypto.pbkdf2.sha256`）

`pbkdf2SHA256(options)` 通过系统 CommonCrypto (`CCKeyDerivationPBKDF`) 提供固定 **PBKDF2-HMAC-SHA256**（RFC 8018 §5.2）密码派生。

```json
{
  "minHostVersion": "2.1.3",
  "requiredCapabilities": ["crypto.pbkdf2.sha256"]
}
```

## 用法

```js
import { pbkdf2SHA256 } from '@upic/plugin-sdk';

const keyHex = pbkdf2SHA256({
  password: { value: protocolPassword, encoding: 'utf8' },
  salt: { value: protocolSalt, encoding: 'base64' },
  iterations: protocolIterations, // 必填，无默认值
  length: 32,                     // 默认 32 字节
  encoding: 'hex',                // 默认小写 hex
});
```

完整示例见 [examples/password-metadata/plugin.mjs](../examples/password-metadata/plugin.mjs)。

## 参数与工作量上限

| 参数 | 规范 |
| --- | --- |
| `password` | 必填 `{ value, encoding }`，最多 32768 解码字节（不做空白裁剪或 Unicode 归一化） |
| `salt` | 必填 `{ value, encoding }`，最多 32768 解码字节 |
| `iterations` | 必填整数，`1–1000000` |
| `length` | 输出字节数，整数 `1–64`，默认 `32` |
| `encoding` | 小写 `hex`（默认）、带补位 `base64` 或无补位 `base64url` |

- 单次工作量限制：`iterations × ceil(length / 32) ≤ 1000000`（1–32 字节输出最多 100 万次迭代；33–64 字节输出最多 50 万次迭代）。
- 密码与派生密钥不得写入日志、错误消息、历史记录或 `prepared` 请求状态。
- 校验向量覆盖 RFC 7914 §11 及 OpenSSL 3 互操作用例（可通过 `node tests/oracles/verify-pbkdf2.mjs` 单独复核）。
