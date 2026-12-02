# 多行配置字段

SDK 0.8.0，2026-10-03。`PluginField.multiline` 是 text / secret 的可选布尔展示属性，不是新的字段种类。它用于 PEM 私钥、证书文本或多行普通配置；不会读取本地文件，也不增加脚本权限。

在完整 manifest 中使用以下字段，并保留其他必填元数据：

```json
{
  "sdkVersion": 2,
  "requiredCapabilities": ["config.multiline"],
  "fields": [
    { "id": "note", "label": "多行说明", "type": "text", "required": false, "multiline": true },
    { "id": "privateKey", "label": "私钥 PEM", "type": "secret", "required": true,
      "credentialRole": "secret", "multiline": true }
  ]
}
```

`multiline: true` 要求协议 2 和明确的 `config.multiline`。省略、null 或 false 保留原来的单行行为；choice / toggle 不允许声明 true 或 false。构建、打包和原生安装/读取都独立验证这些条件；CLI 错误包含 `fields[n].multiline`。旧协议 1 宿主按协议拒绝，支持协议 2 但不认识该能力的宿主按能力拒绝。功能声明不能绕过插件信任、更新审查或网络白名单。

多行 text 值进入 `ctx.config`，多行 secret 进入 `ctx.secrets`；值仍为字符串，可选字段可能缺失。保存合同保留首尾空格、LF / CRLF 及空行，不自动 trim、拆行或重新编码。空字符串不等于缺少字段；是否必填由 `required` 与业务逻辑判断。展示属性不改变已有配置存储/同步方式，私钥必须保持 secret 分类。

```js
const note = ctx.config.note;
if (note !== undefined && typeof note !== 'string') {
  throw new Error('Note must be text');
}
const privateKeyPEM = ctx.secrets.privateKey;
if (typeof privateKeyPEM !== 'string' || privateKeyPEM.length === 0) {
  throw new Error('Private key is required');
}
```

`field`、`secret`、`optionalSecret` 和 `text` 面向单行值，继续拒绝换行等控制字符。多行值直接读取并交给对应业务解析器；例如 `rsaSign` 会独立检查 PEM 格式、密钥种类和大小。不应把多行值直接拼入 HTTP 请求头，更不能把私钥或服务端回显写进日志、错误或历史记录。

完整 [RSA 示例 0.2.0](../examples/rsa-metadata/manifest.json) 同时声明 `crypto.rsa.pkcs1v15.sha256` 与 `config.multiline`。它是合成签名示例，不对应真实云服务。已有插件改变字段或增加能力时应增加自己的版本，原始已安装版本不能就地替换；六个官方 0.1.4 包保持不变。

验证采用 Node 与 Swift 共用的 16 组 manifest fixture，覆盖旧字段、false/null、两种合法类型、非法 choice/toggle、错误 JSON 类型、协议/能力缺失。另有实际 CLI → ZIP → 原生安装 → QuickJS 的 RSA 示例测试，以及保留 LF、CRLF、首尾空格的原生执行测试。它们证明配置合同与运行数据通路，不替代 macOS / iOS 表单输入和辅助功能的界面验收。
