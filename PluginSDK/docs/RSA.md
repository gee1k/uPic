# RSA 元数据签名

SDK 0.6.0，2026-10-03。`rsaSign({ privateKeyPEM, message, encoding? })` 提供固定 **RSASSA-PKCS1-v1_5 + SHA-256** 原语，原生 `uPic.crypto.rsaSign(options)` 使用相同参数。它不会构造 JWT/JWS、选择 claims、处理 OAuth、排序请求头或生成服务签名串；这些规则应保留在插件自己的模块里。

```js
import { rsaSign } from '@upic/plugin-sdk';

const privateKeyPEM = ctx.secrets.privateKey;
if (typeof privateKeyPEM !== 'string' || privateKeyPEM.length === 0) {
  throw new Error('Private key is required');
}

const signature = rsaSign({
  privateKeyPEM,
  message: canonicalRequest,
  encoding: 'base64',
});
```

`canonicalRequest` 由插件根据目标协议构造。PEM 必须保留换行，从已授权的 `ctx.secrets` 直接读取并检查类型；`secret()` / `optionalSecret()` 面向单行请求凭据，会拒绝换行，不能用于 PEM。`rsaSign` 继续执行专属 PEM、编码和大小校验。不要把签名私钥放进普通配置、返回历史、错误或日志。Base64 是默认输出，带规范 padding；也可选择小写 hex 或不带 padding 的 Base64URL。

可编译、参与严格 JSDoc 检查的完整合成插件见 [examples/rsa-metadata](../examples/rsa-metadata/plugin.mjs)。它仅演示秘密字段读取、签名和 JSON 响应，不对应真实云服务。

从 SDK 0.8.0 起，示例 0.2.0 的 `privateKey` 字段明确设置 `type: "secret"`、`multiline: true`，并要求 `config.multiline`，让原生表单提供保留换行的多行输入。仅支持 RSA 原语的旧宿主会因缺少该配置能力而拒绝安装；不会将 PEM 当作单行令牌编辑。见[多行字段合同](MULTILINE.md)。

## 输入合同

| 项目 | 支持范围 |
| --- | --- |
| 私钥 | 单个未加密 PEM，最多 16384 ASCII 字节；不读取文件路径或钥匙串引用 |
| PEM 格式 | `RSA PRIVATE KEY` 的 PKCS#1，或 `PRIVATE KEY` 的 PKCS#8 PrivateKeyInfo v0 |
| 行格式 | 规范 Base64、每行 64 字符（末行可更短），LF 或 CRLF；允许文档外的 ASCII 空格、tab、换行 |
| RSA 结构 | 两素数 PKCS#1 v0，正整数且严格 DER；2048–4096 位，奇数公开指数至少 3 且可表示为 UInt32 |
| PKCS#8 算法 | 只接受 rsaEncryption OID `1.2.840.113549.1.1.1` 及显式 NULL 参数 |
| 消息 | UTF-8 文本，最多 32768 字节；允许空消息，保留 Unicode、NUL 和换行 |

拒绝加密 PEM、口令参数、公钥/证书、EC、RSA-PSS 限制密钥、PKCS#8 v1/attributes、多个文档、文档前后的其他文字、尾随 DER、BER/非最短整数，以及错误的类型、长度、选项或输出编码。输入先有界解析，再导入 Security；算法和 padding 不能由调用方切换。不支持解密、验签 API、密钥生成、PEM/JWK 转换或上传文件字节签名。

ASN.1 结构与格式校验由精确锁定的 [Apple SwiftASN1 1.7.3](https://github.com/apple/swift-asn1/releases/tag/1.7.3) 完成；包要求 Swift 6.1，工程使用 Swift 6.2+、iOS/macOS 26。运行时只有纯 Swift 解析库与系统 Security，不引入 BoringSSL。导入使用 [SecKeyCreateWithData](https://developer.apple.com/documentation/security/seckeycreatewithdata(_:_:_:))，签名使用 [SecKeyCreateSignature](https://developer.apple.com/documentation/security/seckeycreatesignature(_:_:_:_:))；临时 SecKey 不写入 Keychain。系统仍负责私钥导入和实际签名，uPic 不自行实现 RSA 运算。

解析和系统错误统一转为固定失败，不把 ASN.1 原始诊断或 Security 错误中的输入细节传给插件。同步回调前后检查取消/超时，但不能中断 Security 调用中间的计算，所以 PEM、消息和 RSA 位数均设有固定上限。这不承诺对 JavaScript 字符串、Swift Data 或系统对象做可靠的内存清零。

## 兼容性与测试

需要显式声明：

```json
{ "sdkVersion": 2, "requiredCapabilities": ["crypto.rsa.pkcs1v15.sha256", "config.multiline"] }
```

不能用宽泛的 `crypto.rsa`，也不能将本能力视为 RSA-PSS、ECDSA、OAuth 或任意签名协议。未知能力在作者工具和宿主中独立拒绝；新增能力要求进入现有升级审查，且不扩大网络/文件权限。

`config.multiline` 是此示例多行配置所需；RSA 原语本身仍只要求 `crypto.rsa.pkcs1v15.sha256`。不使用多行配置的插件无需仅因调用 RSA 而声明配置能力。

固定 fixture 包含专门生成、公开的测试私钥：1024 位仅用于拒绝测试，2048/4096 位覆盖允许范围。OpenSSL 生成固定答案；Node 用公钥独立验签；Python 仅用公开 n/e 和模幂复核 PKCS#1 编码；Swift Security 及真实 QuickJS 桥核对相同答案。另有 PEM/DER、算法 OID、尾随字节、错误版本、属性、缺少 NULL、4097 位结构和输入大小拒绝测试。fixture 不属于任何用户或发布者，也不随插件包或 npm SDK 发出。

通用原语可以支撑 [OCI RSA-SHA256](https://docs.oracle.com/en-us/iaas/Content/API/Concepts/signingrequests.htm) 或 [Google Cloud Storage RSA 签名](https://docs.cloud.google.com/storage/docs/access-control/signing-urls-manually) 等协议的作者实现；本轮没有相应官方插件、OAuth 流程或真实服务验收。
