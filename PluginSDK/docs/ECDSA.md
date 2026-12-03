# P-256 元数据签名与验签

SDK 0.11.0，2026-10-03。`ecdsaP256Sign` / `ecdsaP256Verify` 提供固定 **ECDSA、NIST P-256、SHA-256** 的通用原语。CryptoKit 执行曲线运算，SwiftASN1 严格解析容器；不会生成服务商 canonical request、URL 授权策略或 JWT。服务协议仍由插件实现。

```js
import { ecdsaP256Sign, ecdsaP256Verify } from '@upic/plugin-sdk';

const signature = ecdsaP256Sign({
  privateKeyPEM,             // 从 ctx.secrets 的多行秘密字段读取，不能用单行 secret()
  message: canonicalText,    // 原始 UTF-8 消息，函数内部恰好做一次 SHA-256
  signatureFormat: 'p1363',  // 必填：'der' 或 'p1363'
  encoding: 'base64url',     // 可选：默认 'base64'；另有 'hex'
});

const authentic = ecdsaP256Verify({
  publicKeyPEM,              // 通过可信渠道配置的公钥，不采用待验签响应提供的公钥
  message: canonicalText,
  signature,
  signatureFormat: 'p1363',
  encoding: 'base64url',     // 验签必填，不从内容猜测
});
if (!authentic) throw new Error('Signature verification failed');
```

原生 `uPic.crypto.ecdsaP256Sign(options)` / `ecdsaP256Verify(options)` 使用相同参数和返回类型。验签返回真正的 JavaScript `boolean`，不是字符串。不要把摘要的 hex 文本当作原始消息传入；本接口没有预哈希模式，不提供文件内容或流式签名。

## 两个独立的格式选择

| 选项 | 合同 |
| --- | --- |
| `signatureFormat: 'der'` | 严格 DER `SEQUENCE(INTEGER r, INTEGER s)`，8–72 字节；整数最短且为正，不接受尾随字节或 BER |
| `signatureFormat: 'p1363'` | 固定 64 字节，两个 32 字节大端整数 `r || s`，保留每个整数的前导零 |
| `encoding: 'hex'` | 整字节十六进制，接受大小写，签名输出小写 |
| `encoding: 'base64'` | 规范且带 padding 的标准 Base64，签名默认值 |
| `encoding: 'base64url'` | 接受规范带/不带 padding 的 Base64URL，签名输出不带 padding |

`encoding` 不改变 DER/P1363 结构；选择 Base64URL 不会自动切换为 P1363。两个格式都要求 `r`、`s` 在 `1..<n`，其中 `n` 是 P-256 子群阶。接受有效 high-S 和 low-S 签名；不承诺生成的签名字节稳定或采用某种 low-S 规范。比较签名字节不能代替验签。

**格式正确，但消息、公钥或签名值不匹配：返回 `false`。** 缺少参数、畸形编码/DER、超限、曲线不对、非法密钥或 `r/s` 越界：抛出固定错误，不包含密钥、消息或底层解析诊断。原生和 SDK 独立做边界校验；完整 ASN.1/曲线校验由宿主完成。

## 密钥与字节边界

| 项目 | 支持范围 |
| --- | --- |
| PEM 文本 | 单个未加密文档，最多 16384 ASCII 字节；规范 64 字符 Base64 行（末行可短），LF/CRLF，文档外可有 ASCII 空格/tab/换行 |
| SEC1 私钥 | `EC PRIVATE KEY`、ECPrivateKey v1、32 字节标量；必须包含 named P-256 参数；公钥点可省略，存在时必须和私钥一致 |
| PKCS#8 私钥 | `PRIVATE KEY`、PrivateKeyInfo v0、`id-ecPublicKey` + `prime256v1`；内层 SEC1 可继承外层曲线，显式内层曲线必须一致 |
| SPKI 公钥 | `PUBLIC KEY`、`id-ecPublicKey` + `prime256v1`；只接受无 unused bits 的 65 字节未压缩点 |
| 消息 | UTF-8 文本，最多 32768 字节，保留 NUL、Unicode、空白与换行，支持空消息；SDK 拒绝孤立 UTF-16 surrogate |

拒绝 RSA、P-384/P-521、secp256k1、EC-DH 算法标识、显式曲线参数、加密 PEM、PKCS#8 v1/attributes、证书、JWK、多个 PEM、文档外文字、尾随 DER、BER/非最短整数、压缩点，以及口令/算法切换等未知选项。格式解析后使用 CryptoKit 的原始标量/公钥点构造器，避免宽松 PEM 导入器悄悄接受其他容器。不会生成密钥、读取文件或持久化私钥。

私钥配置应为多行 `secret` 字段；公钥可为多行 `text`。不要将私钥写入普通配置、上传历史、错误或日志。配置字段来源、签名串、受信任公钥、时间戳和重放规则由插件作者按真实协议决定。本接口不承诺可靠清零 JavaScript 字符串或 Swift/CryptoKit 对象。同步 native 调用前后检查取消与超时，不能中断运算中间；PEM 与消息的固定上限限制单次工作量。

## 能力声明与可运行示例

将声明合入完整 manifest：

```json
{ "sdkVersion": 2, "requiredCapabilities": ["crypto.ecdsa.p256.sha256", "config.multiline"] }
```

ECDSA 原语要求 `crypto.ecdsa.p256.sha256`；`config.multiline` 仅用于示例中的原生多行字段。旧宿主按协议或未知能力拒绝安装/执行，新增能力会进入现有升级审查。能力不增加网络、文件或密钥读取权限。

[ecdsa-metadata 示例](../examples/ecdsa-metadata/plugin.mjs) 演示 P1363/Base64URL 签署请求中的对象键，以及 DER/Base64 验证响应 URL。示例通过真实 CLI 打包、原生 Catalog 安装及 QuickJS 执行测试；它使用合成上传协议，没有云服务上传验收，也不表示 CloudFront/JWS 已有官方插件。官方 `0.1.4` 归档包字节保持不变，SDK 已通过 npm 公开分发（`@upic/plugin-sdk`）。

## 独立验证与依据

公开测试 fixture 包括 [RFC 6979 A.2.5](https://www.rfc-editor.org/rfc/rfc6979#appendix-A.2.5) 的两条 P-256/SHA-256 签名及 Node/OpenSSL 的 Unicode/NUL 与合成响应。这里使用 RFC 的固定答案验证兼容性，**不承诺实现 RFC 6979 的确定性 nonce**。CryptoKit 生成的签名由 Node 独立验签，DER 还由 `openssl dgst -sha256 -verify` 验证；DER/P1363 和全部外层编码都有回归。

容器依据 [RFC 5915](https://www.rfc-editor.org/rfc/rfc5915) 与 [RFC 5480](https://www.rfc-editor.org/rfc/rfc5480)，`r || s` 也对应 [RFC 7518 §3.4](https://www.rfc-editor.org/rfc/rfc7518#section-3.4) 使用的签名字节形态。系统算法使用 [CryptoKit P256.Signing](https://developer.apple.com/documentation/cryptokit/p256/signing)；宿主只写严格容器校验，没有自实现椭圆曲线或随机 nonce 算法。
