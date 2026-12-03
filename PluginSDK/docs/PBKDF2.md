# PBKDF2-HMAC-SHA256 密码派生

SDK 0.12.0，2026-10-03。`pbkdf2SHA256(options)` 通过系统 CommonCrypto 派生密码密钥，固定使用 **PBKDF2-HMAC-SHA256**。它补足密码派生能力；HKDF 适合从已有密钥材料提取/扩展，不能替代增加密码猜测成本的 PBKDF2。

```js
import { pbkdf2SHA256 } from '@upic/plugin-sdk';

const keyHex = pbkdf2SHA256({
  password: { value: protocolPassword, encoding: 'utf8' },
  salt: { value: protocolSalt, encoding: 'base64' },
  iterations: protocolIterations, // 必填，无默认值
  length: 32,                     // 字节；省略时为 32
  encoding: 'hex',                // 省略时为小写 hex
});
```

`protocolPassword`、`protocolSalt`、`protocolIterations` 必须来自插件所实现协议。函数不生成 salt，不自动调整迭代次数，不推断输入编码，不裁剪空白或做 Unicode 归一化。不提供登录、密码验证、远端凭据刷新或服务商认证协议，也不读取上传文件内容。原生 `uPic.crypto.pbkdf2SHA256(options)` 参数合同相同，返回编码后的密钥字符串。

## 输入、输出与工作量

| 参数 | 合同 |
| --- | --- |
| `password` | 必填 `{value, encoding}`，最多 32768 解码字节 |
| `salt` | 必填 `{value, encoding}`，最多 32768 解码字节 |
| `iterations` | 必填整数，1–1000000 |
| `length` | 输出字节数，整数 1–64，默认 32 |
| `encoding` | 输出为 `hex`（默认）、规范带 padding 的 `base64` 或不带 padding 的 `base64url` |

还必须满足：`iterations × ceil(length / 32) ≤ 1000000`。PBKDF2 的 HMAC-SHA256 每个输出块为 32 字节，输出变长会增加计算次数，因此只限制 `iterations` 不足以限制单次工作量。

- 1–32 字节输出：最多 100 万次迭代。
- 33–64 字节输出：最多 50 万次迭代。
- 60 万次迭代、32 字节输出可用；相同迭代次数配 64 字节会明确拒绝。

这是同步插件宿主的资源限制，不是 PBKDF2 的数学上限或对所有设备的耗时保证。需要更大输出或更多迭代的协议暂不兼容；**不能降低迭代次数或截断用户要求来绕过限制**。整个 hook 仍受现有时间/取消限制。CommonCrypto 正在执行时无法由 QuickJS interrupt 中断；回调前后会检查，所以本 API 在调用系统前限制参数及单次工作量，不开放按目标耗时自动校准。

输入编码沿用严格合同：`utf8` 保留 Unicode、NUL、空白和换行，SDK 拒绝孤立 surrogate；`hex` 为完整字节且可大小写；标准 Base64 必须规范带 padding；Base64URL 可规范带/不带 padding。拒绝空白、混合字母表、非零 padding 尾位、错误类型、缺失字段、null、未知选项和超限数据。

支持空密码、空 salt 和低迭代次数用于标准互操作及固定向量，**它们不是新协议的安全默认值**。新协议应采用适当的独立随机 salt、按实际安全/性能要求选择迭代次数，并明确密码文本的编码/归一化规则。已有协议必须逐字节兼容，不能由 SDK 自行改变。密码和派生密钥不得进入日志、错误、普通配置、上传历史或 prepared checkpoint；系统故障不会返回部分输出。该接口不承诺 JavaScript/Swift 字符串的可靠内存清零。

## 能力、边界与示例

将以下要求合入完整 manifest：

```json
{ "sdkVersion": 2, "requiredCapabilities": ["crypto.pbkdf2.sha256"] }
```

能力只承诺上述固定算法与边界，不代表其他摘要、scrypt、Argon2、校准或任意 KDF。协议 1 拒绝非空能力声明；旧协议 2 宿主按未知能力拒绝安装/执行。升级新增能力走已有审核，不增加文件、网络或凭据读取权限。

[password-metadata 示例](../examples/password-metadata/plugin.mjs) 展示完整、可打包的合成流程：PBKDF2 得到基础密钥，再用 HKDF 的不同 `info` 为请求 HMAC 与响应 AES-GCM 分开派生密钥。`prepareUpload` 只返回请求 MAC，`finishUpload` 使用相同原配置重新派生，并先认证解密再解析 UTF-8 JSON。基础密钥与用途密钥不写入 prepared 状态。示例的 HKDF/HMAC/AEAD/多行字段有各自明确能力声明。

这不是真实云服务协议或登录方案，尚无云服务上传验收。对密码做 PBKDF2 后直接当作 bearer token 发出，并不会自动提供挑战响应、重放保护或抵御离线猜测；这些属于协议设计。本轮不提供这种服务专属 helper。

## 实现依据与验证

原生调用 Apple [`CCKeyDerivationPBKDF`](https://github.com/apple-oss-distributions/CommonCrypto/blob/main/include/CommonKeyDerivation.h)，固定 `kCCPBKDF2` / `kCCPRFHmacAlgSHA256`。Apple 明确使用密码的原始字节和显式长度；实现为零长度密码提供有效指针，同时仍传入长度 0，避免 C 字符串截断 NUL。PBKDF2 算法依据 [RFC 8018 §5.2](https://www.rfc-editor.org/rfc/rfc8018#section-5.2)，没有在 Swift 或 JavaScript 手写迭代算法。

固定向量包含 [RFC 7914 §11](https://www.rfc-editor.org/rfc/rfc7914#section-11) 的两条 PBKDF2-HMAC-SHA256 答案。其余公共合成向量由 Node crypto 生成并由 [OpenSSL PBKDF2 KDF](https://docs.openssl.org/3.6/man7/EVP_KDF-PBKDF2/) 独立复核，覆盖空字节、全部 256 字节、Unicode/NUL、NFC/NFD 不自动归一化、单/双块输出、32 KiB 输入、100 万轮成本边界及两者组合。

Swift 测试调用实际 CommonCrypto 并核对同一答案；内部失败注入验证拒绝输入不进入系统派生，以及非成功状态不返回部分密钥。真实包→Catalog→QuickJS 测试覆盖 60 万轮密码派生、HKDF 用途分离、HMAC、AEAD 与错误密码拒绝；独立桥测试覆盖默认运行时的最大输入与最大工作量。测试只使用公开合成值，不访问用户凭据。SDK 已通过 npm 公开分发（`@upic/plugin-sdk`），官方 `0.1.4` 归档包保持原字节。

可单独运行 OpenSSL 3 复核：`node tests/oracles/verify-pbkdf2.mjs`。默认使用 PATH 中的 `openssl`，也可通过 `UPIC_TEST_OPENSSL` 指定 OpenSSL 3 路径；普通 `npm run check` 不要求安装 OpenSSL CLI。
