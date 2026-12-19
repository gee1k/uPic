# Cryptographic test fixtures

`crypto-vectors.json` contains SHA-384/512 digest/HMAC answers, including RFC 4231 cases 1 and 6; Python's standard library independently recomputes them.

`hmac-key-encoding.json` contains 20 independently generated Node crypto answers across SHA-256/SHA-1/MD5/SHA-384/SHA-512 and empty, zero, mixed-case and binary hexadecimal keys. Python's standard library recomputes them; native CryptoKit and actual QuickJS calls check the same answers. Its malformed-key cases include signed integers (`+1`, `-0`) that Swift's integer parser accepts but hexadecimal byte decoding must reject. All keys are synthetic public test values.

`hkdf-vectors.json` contains RFC 5869 Appendix A.1–A.3 fixed inputs and outputs. Python HMAC extract/expand, Node `hkdfSync`, native CryptoKit and the real QuickJS bridge independently verify those answers.

`rsa-vectors.json` contains **public test-only private keys**, freshly generated with local OpenSSL for this test suite. They have never represented a user account, plugin publisher or service credential and must never be used outside tests. The 1024-bit key is a rejection fixture; valid boundary fixtures are 2048 and 4096 bits. Each contains PKCS#1/PKCS#8 encodings of the same private key, its public key, and a deterministic SHA-256/PKCS#1-v1.5 signature produced by `openssl dgst -sha256 -sign`. The message includes Unicode, NUL and a newline. Node independently verifies the signature with the public key; native Security checks the same immutable answers. Tests never read a user's keychain or keys.

Fixture generation did not modify installed plugin packages. These files are not shipped in the SDK npm file list or any official plugin package.

`localization-manifests.json` defines shared Node and Swift tests for plugin localization catalogs. The cases cover omitted, null or empty declarations, the `metadata.localization` capability, default languages, case-insensitive duplicate locales and paths, locale and count limits, and safe local JSON paths. The manifest’s inline default language need not have its own catalog. Other tests check Unicode scalar limits and literal percent signs and interpolation syntax. All tests use local fixtures without reading user files or making network requests.

`aead-vectors.json` contains 20 published fixed answers: 15 valid and 3 invalid AES-GCM records from NIST GCMVS (`gcmEncryptExtIV128/192/256.rsp` and `gcmDecrypt128/192/256.rsp`), plus RFC 8439 section 2.8.2 and Appendix A.5. Every entry records its exact official source; NIST names retain key size, PT/AAD lengths and Count. All selected NIST cases use 96-bit IV and 128-bit tag. The downloaded [official archive](https://csrc.nist.gov/CSRC/media/Projects/Cryptographic-Algorithm-Validation-Program/documents/mac/gcmtestvectors.zip) SHA-256 is `f9fc479e134cde2980b3bb7cddbcb567b2cd96fd753835243ed067699f26a023` (retrieved 2026-10-03). Node crypto and native CryptoKit independently verify the fixed answers; no AEAD algorithm is handwritten in production or in the Python oracle. These checks are not a NIST CAVP certification.

## 二进制摘要与 HMAC（SDK 0.10.0）

`byte-auth-vectors.json` 含 26 个固定摘要/HMAC 向量和 32768 字节边界答案。它覆盖五种算法、非 UTF-8、空字节、Unicode/NUL、全部 256 种字节及 [RFC 4231 §4.4–4.5](https://www.rfc-editor.org/rfc/rfc4231.html#section-4.4) 的二进制消息。答案由 Node crypto 生成，再由 `reference-vectors.py` 独立核验；Swift 测试使用同一文件验证实际宿主。`chain` 是 Node AES-256-GCM 生成的非 UTF-8 元数据，用于真实 ZIP→Catalog→QuickJS→AEAD→二进制摘要/HMAC 互操作测试。所有密钥都是固定合成测试值。

## P-256 / SHA-256（SDK 0.11.0）

`ecdsa-p256-vectors.json` 的私钥和公钥全部是公开测试材料。两条签名原样来自 [RFC 6979 A.2.5](https://www.rfc-editor.org/rfc/rfc6979#appendix-A.2.5) 的 SHA-256 `sample` / `test`；同一公开密钥经 Node 转为 SEC1、PKCS#8、SPKI。另两条由 Node 24/OpenSSL 签署 Unicode/NUL 元数据和合成响应 URL，四条均由 Node 与独立 `openssl dgst -sha256 -verify` 验证。fixture 同时保存 DER 和 P1363。P-384/secp256k1 与另一个 P-256 公钥仅用于拒绝/错误密钥测试，均使用公开标量 1。

Swift 定向测试另将 CryptoKit 生成的 48 个签名交给 `tests/oracles/verify-p256.mjs`，Node 验证两种格式，OpenSSL CLI 再验证 DER；它们不依赖宿主 ASN.1 解析器来判定签名是否正确。RFC 答案只用于验签，不表示生产签名具有确定性。测试不会读取任何用户密钥。

## PBKDF2-HMAC-SHA256（SDK 0.12.0）

`pbkdf2-vectors.json` 含 15 个公开测试向量：2 条 [RFC 7914 §11](https://www.rfc-editor.org/rfc/rfc7914#section-11) 固定答案及 Node/OpenSSL 合成向量。包含空值、Unicode/NUL、NFC/NFD、非UTF-8、1/32/33/64字节输出、32KiB输入、单/双块最大成本与最大输入同时达到最大成本。repeat 字段只压缩重复的公开输入，不修改其字节。`chain` 是60万轮 PBKDF2→按用途 HKDF→请求 HMAC / 响应 AES-GCM 的独立 Node 答案，用于真实打包 QuickJS 组合测试。

`node tests/oracles/verify-pbkdf2.mjs` 通过 OpenSSL 3 KDF 复核全部15项；`pkcs5:1` 仅在外部测试工具中允许低轮次/空salt标准向量，不代表产品安全推荐。普通 Node 测试直接使用 crypto.pbkdf2Sync，因此不要求额外 OpenSSL CLI。所有密码、salt 和派生密钥都是公共测试材料，未读取真实用户凭据。

## S3 Content-MD5（插件 0.1.6）

`s3-put-md5.json` 是 Python 标准库 hashlib/hmac 独立生成的固定 Signature V4 答案，使用公开合成凭据；payload 含非 UTF-8 字节。覆盖实际文件 MD5 的 Base64、Unicode/百分号对象键、非默认端口和临时令牌。`reference-vectors.py` 重算摘要、canonical hash 和签名；Node 对生成插件核对固定答案，本机 HTTP fixture 对收到的原始字节计算 MD5。HTTP fixture 仅模拟完整性要求，不宣称验证真实 AWS Object Lock、R2 或 Apple URLSession。
