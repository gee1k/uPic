# 安全随机字节与 HKDF-SHA256

`randomBytes`（`SecRandomCopyBytes`）与 `hkdfSHA256`（CryptoKit RFC 5869）为插件提供同步元数据随机与密钥派生原语。

```json
{
  "minHostVersion": "2.1.3",
  "requiredCapabilities": ["crypto.randombytes", "crypto.hkdf.sha256"]
}
```

仅声明实际使用的能力即可。

## 用法

```js
import { hkdfSHA256, randomBytes } from '@upic/plugin-sdk';

const nonce = randomBytes({ length: 16, encoding: 'base64url' });
const key = hkdfSHA256({
  inputKeyMaterial: { value: configuredKey, encoding: 'base64' },
  salt: { value: nonce, encoding: 'base64url' },
  info: { value: 'example-service/request-key/v1', encoding: 'utf8' },
  length: 32,
  encoding: 'hex',
});
```

## 参数与上限

| 函数 | 默认值 | 上限与规则 |
| --- | --- | --- |
| `randomBytes(options?)` | 16 字节，小写 `hex` | `length` 为 `1–1024` 整数；系统熵源失败直接抛错，无弱随机回退 |
| `hkdfSHA256(options)` | 32 字节，小写 `hex`；`salt` / `info` 默认空 | `inputKeyMaterial` / `salt` / `info` 各上限 32768 解码字节；输出 `1–8160` 字节 |

- 字节输入均采用 `{ value, encoding }`（严格 `utf8` / `hex` / `base64` / `base64url`）；输出支持小写 `hex`、带补位 `base64` 或无补位 `base64url`。
- HKDF 用于从高熵密钥材料派生子密钥，**不是密码加固函数**（口令派生请使用 [PBKDF2.md](PBKDF2.md)）。
- 完成阶段应直接读取 `ctx.prepared`，切勿在 `finishUpload` 中重新生成随机数。
