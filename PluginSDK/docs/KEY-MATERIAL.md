# 安全随机字节与 HKDF

SDK 0.5.0，2026-10-03。这两个同步原语只处理插件内存中的少量元数据。它们不开放文件读取、不改变上传内容、不写入系统钥匙串，也不持久保存生成结果；服务协议和凭证生命周期继续由插件实现。

```js
import { randomBytes, hkdfSHA256 } from '@upic/plugin-sdk';

const nonce = randomBytes({ length: 16, encoding: 'base64url' });
const key = hkdfSHA256({
  inputKeyMaterial: { value: configuredKey, encoding: 'base64' },
  salt: { value: nonce, encoding: 'base64url' },
  info: { value: 'example-service/request-key/v1', encoding: 'utf8' },
  length: 32,
  encoding: 'hex',
});
```

这个示例只展示参数编码，不是一种上传认证协议。随机 nonce、salt 和 `info` 的用途与传输方式必须符合目标协议；不同用途的派生通常需要不同 `info`。HKDF 不增加输入熵、**不是密码加固函数**，也不替代 PBKDF2、scrypt 或 Argon2。

| 函数 | 默认值 | 上限与错误 |
| --- | --- | --- |
| `randomBytes(options?)` | 16 字节，小写 hex | 长度为 1–1024 的整数；系统熵源失败立即报错，没有 Math.random 或固定种子的回退 |
| `hkdfSHA256(options)` | 输出 32 字节、小写 hex；salt/info 均为空字节 | 每份 IKM/salt/info 至多 32768 解码字节；输出为 1–8160 字节，符合 255 个 SHA-256 block 上限 |

`UPicCryptoInput` 必须明确提供 `{ value, encoding }`。`utf8` 按文本字节处理，保留 Unicode 和 NUL；`hex` 要求完整字节，允许大小写；标准 `base64` 要求规范 padding；`base64url` 接受规范的有/无 padding 形式。空字节串合法。拒绝空白、混合字母表、非零 padding 尾位、错误类型、非法 Unicode、未知选项与越界长度。所有输出编码为小写 hex、规范带 padding 的 Base64 或不带 padding 的 Base64URL。

原生 `uPic.crypto.randomBytes(options)` 与 `uPic.crypto.hkdfSHA256(options)` 使用相同对象参数合同；旧 digest/HMAC/base64 位置参数不变。SDK 做输入归一化，原生再次独立检查类型、规范编码、长度和选项，**先校验再调用 Security/CryptoKit**。原生输入 JSON 另有 256 KiB 上限；上传文件没有进入这些接口。同步调用前后检查取消/时间限制；原生算法执行期间不能被 JavaScript interrupt 抢占，因此只开放有明确工作量上限的原语。

必须在 manifest 中声明：

```json
{ "sdkVersion": 2, "requiredCapabilities": ["crypto.randombytes", "crypto.hkdf.sha256"] }
```

只列实际使用项。旧协议检查会拒绝协议 2；协议 2 宿主如果没有对应能力，也会在安装与每次执行前拒绝。能力不会添加网络或文件权限。新的随机数每次调用都可能不同；hook 可能在新解释器中执行，完成阶段应使用原来的 `ctx.prepared`，不能重新生成原请求的 nonce 或签名。

宿主随机数来自 [SecRandomCopyBytes](https://developer.apple.com/documentation/security/secrandomcopybytes(_:_:_:))；HKDF 来自 [CryptoKit HKDF](https://developer.apple.com/documentation/cryptokit/hkdf)，执行 [RFC 5869](https://www.rfc-editor.org/rfc/rfc5869.html) 的完整 extract-and-expand。固定 RFC A.1–A.3 向量在 Python 标准库、Node crypto 与原生 CryptoKit/真实 QuickJS 桥中独立核对。系统随机源失败通过内部注入测试；该注入不暴露给插件，不提供可设种子的生产 API。
