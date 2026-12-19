# 多行配置字段（`config.multiline`）

`multiline: true` 是 `text` 与 `secret` 字段的可选属性，用于 PEM 私钥、证书文本或 JSON 等多行输入。

## Manifest 声明

```json
{
  "minHostVersion": "2.1.3",
  "requiredCapabilities": ["config.multiline"],
  "fields": [
    { "id": "headersJSON", "label": "Custom Headers (JSON)", "type": "text", "required": false, "multiline": true },
    { "id": "privateKey", "label": "Private Key (PEM)", "type": "secret", "required": true, "credentialRole": "secret", "multiline": true }
  ]
}
```

- 仅 `text` / `secret` 字段可设置 `multiline: true`（`choice` / `toggle` 不可声明 `multiline`）。
- 保存时原样保留首尾空格、空行与 `LF` / `CRLF` 换行，不自动裁剪。

## 读取方式

单行工具 `field()` / `secret()` 会拒绝换行字符；多行值应直接从 `ctx.config` 或 `ctx.secrets` 读取并校验：

```js
const headers = ctx.config.headersJSON;
if (headers !== undefined && typeof headers !== 'string') {
  throw new Error('Custom headers must be text');
}

const privateKeyPEM = ctx.secrets.privateKey;
if (typeof privateKeyPEM !== 'string' || privateKeyPEM.length === 0) {
  throw new Error('Private key is required');
}
```

> 切勿将多行值直接拼入 HTTP 请求头，也不要将私钥写入日志、错误或历史记录。完整可编译示例见 [examples/rsa-metadata](../examples/rsa-metadata/manifest.json)。
