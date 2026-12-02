# AES-GCM 与 ChaCha20-Poly1305 小数据接口

SDK 0.7.0，2026-10-03。四个同步函数由 Apple CryptoKit 实现，不在 JavaScript 中实现密码算法：

| SDK / 原生函数 | manifest 协议 2 能力 | 密钥字节数 |
| --- | --- | --- |
| `aesGCMSeal(options)` / `aesGCMOpen(options)` | `crypto.aes.gcm` | 16、24 或 32 |
| `chachaPolySeal(options)` / `chachaPolyOpen(options)` | `crypto.chacha20poly1305` | 32 |

原生 `uPic.crypto` 中的同名方法使用相同参数、结果形状。ChaCha 接口指 IETF ChaCha20-Poly1305，不是 XChaCha20；AES 接口只提供 GCM，不包括 CBC、CTR 或截短 tag。服务协议、字段组织及密钥生命周期仍由插件实现。

```js
import { aesGCMSeal, aesGCMOpen } from '@upic/plugin-sdk';

const key = { value: configuredKey, encoding: 'base64' };
const aad = { value: 'example-service/metadata/v1', encoding: 'utf8' };
const box = aesGCMSeal({
  key,
  plaintext: { value: metadataJSON, encoding: 'utf8' },
  aad,
});
// box: { nonce, ciphertext, tag, encoding: 'base64' }
const plaintextBase64 = aesGCMOpen({ key, box, aad });
```

SDK 0.9.0 起需要文本时显式调用 `decodeUTF8(plaintextBase64, { encoding: 'base64' })`，再按协议解析。它有 32 KiB 上限、严格拒绝非法 UTF-8 并保留 BOM，AEAD 原有返回值和宿主 ABI 不变。[完整示例](../examples/aead-metadata/plugin.mjs) 在认证成功后恢复 JSON，坏 tag 不返回明文，已认证但非法 UTF-8 的字节仍会拒绝。

这是参数示例，不是某个存储服务的协议。AAD（附加认证数据）会被认证但不会被加密，也不包含在输出 box 中；调用方必须按照协议保存并提供完全相同的字节。示例返回 Base64 明文字节，没有擅自做 UTF-8 解码。密钥输入是明确编码的字节，不进行口令派生、不增加输入熵，也不接受文件路径或 Keychain 引用。

## 编码、默认值与上限

Seal 接收 `{ key, plaintext, nonce?, aad?, encoding? }`。所有字节输入使用 `{ value, encoding }`，沿用严格 `utf8` / `hex` / `base64` / `base64url` 合同。Open 接收 `{ key, box, aad?, encoding? }`。

| 字段 | 合同 |
| --- | --- |
| plaintext / ciphertext | 最多 32768 解码字节；允许空值和任意二进制内容 |
| aad | 最多 32768 解码字节，省略时为空字节 |
| nonce | 固定 12 字节；Seal 省略时由宿主的 SecRandomCopyBytes 产生，失败直接拒绝 |
| tag | 固定 16 字节；不接受截短或更长的 tag |
| encoding | 输出默认规范带 padding 的 Base64；可选小写 hex 或无 padding 的 Base64URL |
| box | 精确包含 `nonce`、`ciphertext`、`tag`、`encoding` 四项；三个字节字符串共用 box.encoding |

显式提供 nonce 时，插件必须保证**同一密钥下不重复 nonce**；宿主不会跨解释器或跨设备追踪调用方的 nonce。默认随机 nonce 不代表永久保存的计数器或无碰撞保证。完成 hook 应使用原来的 `ctx.prepared`，不能为了恢复任务重新生成原请求的 nonce。

SDK 先规范化输入，原生随后独立验证类型、字段、编码和大小。未知字段、null、未声明 box 编码、无效 UTF-8、模糊 Base64、错误密钥长度及超限数据都会拒绝。所有输入检查在实际加密/解密前完成；错误 key、nonce、AAD、ciphertext 或 tag 均导致固定认证失败，**不返回部分明文**，也不告诉插件哪一部分不匹配。Open 仅返回已认证字节的编码结果，不做容错 UTF-8 转换。

没有 `combined` 隐式格式，作者可以按目标协议安排 nonce/ciphertext/tag 的传输。这些函数不能读取上传文件，不能改变原生文件/multipart 请求体，因此不等于文件加密上传能力，也不增加网络权限。

## 原生与兼容性

使用 [CryptoKit AES.GCM](https://developer.apple.com/documentation/cryptokit/aes/gcm) / [ChaChaPoly](https://developer.apple.com/documentation/cryptokit/chachapoly) 的 DataProtocol API，不使用仅系统 27 新增的 in-place/RawSpan 重载；工程的 iOS/macOS 26 基线可用，无新增依赖。密钥只在本次调用中临时使用，不持久保存，也不承诺对 JS/Swift/系统对象做可靠内存清零。

Seal 是原生桥新增的结构化返回值，C 桥仅为这两个新 operation 使用 JSON 解析生成对象；旧 digest/HMAC/base64/random/HKDF/RSA 返回字符串保持不变。输入 JSON、QuickJS 堆与截止时间仍有原有上限，回调前后检查取消/超时；同步 CryptoKit 运算中间不可被 JS interrupt 抢占，故固定数据规模。

按实际使用项声明：

```json
{
  "sdkVersion": 2,
  "requiredCapabilities": ["crypto.aes.gcm", "crypto.chacha20poly1305"]
}
```

旧宿主拒绝协议 2；支持协议 2 但不支持对应能力的宿主也拒绝安装/执行。新增要求进入升级审查，不替代用户信任，也不扩大权限。官方 0.1.4 归档和当前 0.1.5 包均未使用这些工具；本轮官方升级只带来通用结果 URL 校验改进。

## 验证范围

固定 fixture 来自 [NIST GCMVS 官方向量](https://csrc.nist.gov/projects/cryptographic-algorithm-validation-program/cavp-testing-block-cipher-modes) 与 [RFC 8439 §2.8.2 / Appendix A.5](https://www.rfc-editor.org/rfc/rfc8439.html#section-2.8.2)：15 个 AES 128/192/256 位成功样例、3 个 NIST 认证失败样例，以及 2 个 ChaCha20-Poly1305 样例。AES 覆盖空消息、空 AAD、只有 AAD、非整块长度与多块数据。

Node crypto 和原生 CryptoKit 分别核对这些固定答案；真实 QuickJS 桥验证结构化返回和旧字符串 ABI。测试还分别翻转 key、nonce、AAD、密文、tag，覆盖熵源失败、明确 nonce 不重复生成、编码歧义、零长度、15/16/17 与 63/64/65 字节边界、32 KiB 上限及 Unicode/NUL。通过这些向量不等于 CAVP 认证，亦不表示完成某个真实存储服务的上传验收。
