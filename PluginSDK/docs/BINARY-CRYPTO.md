# 二进制摘要与 HMAC（`crypto.bytes`）

`digestBytes` 与 `hmacBytes` 对显式编码的内存小数据计算摘要或 HMAC（支持 `sha512`、`sha384`、`sha256`、`sha1`、`md5`）。仅使用此能力中的 SHA-384/512 时，无需额外声明 `crypto.sha384` / `crypto.sha512`。

```json
{
  "minHostVersion": "2.1.3",
  "requiredCapabilities": ["crypto.bytes"]
}
```

## 用法

```js
import { digestBytes, hmacBytes } from '@upic/plugin-sdk';

const data = { value: 'AP+A3Q==', encoding: 'base64' }; // 00 ff 80 dd
const hash = digestBytes({ algorithm: 'sha256', data });
const mac = hmacBytes({
  algorithm: 'sha256',
  key: { value: 'aabbccdd', encoding: 'hex' },
  message: data,
  encoding: 'base64url',
});
```

可编译示例见 [examples/binary-metadata/plugin.mjs](../examples/binary-metadata/plugin.mjs)。

## 编码与上限

`data`、`key`、`message` 均使用 `{ value, encoding }`，每项解码上限 **32768 字节**：

| 输入 `encoding` | 规则 |
| --- | --- |
| `utf8` | 原样编码 Unicode 文本（保留 NUL、空白与 BOM，拒绝孤立代理字符） |
| `hex` | 完整偶数字节，大小写均可；拒绝空白与 `0x` 前缀 |
| `base64` | 标准 `+/` 字母表，要求规范 `=` 补位且尾位为零 |
| `base64url` | `-_` 字母表，接受规范有/无补位形式 |

- 输出 `encoding` 默认为小写 `hex`，可选带补位 `base64` 或无补位 `base64url`。
- 畸形编码、未知选项或超限输入均抛出不含输入值与密钥的固定错误。
- 与 `digest` / `hmac` 的区别：文本接口始终按 UTF-8 字符字节计算；处理非 UTF-8 原始字节（如文件摘要字节或 AEAD 输出）请使用 `digestBytes` / `hmacBytes`。
