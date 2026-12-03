# 官方插件协议依据与验证边界

协议依据核查日期：2026-12-03。以下十个官方插件当前均为 **`1.0.0`**（协议 `2`，均启用 `metadata.localization`，并按服务能力启用 `upload.naming`、`object.delete` 或 `config.multiline`），实现单次文件请求（WebDAV 可选附带父目录 `MKCOL` 预检）；S3 自 `0.1.6` 起增加已签名的 Content-MD5，各既有服务底层上传协议与签名向量不变，尚未全部完成真实账号上传验收。此前 R2 的实际联调不代表其他服务通过；离线签名一致不代表账号权限、区域、CORS/CDN 或公开链接已验证。插件不改变 ACL；访问地址必须由用户配置好公开读取或 CDN。非图片文件由具体服务决定是否接受，Imgur 本插件仅接受 image/*。

| 插件 | 当前协议 | 输入与结果 |
| --- | --- | --- |
| S3 兼容 | AWS Signature V4、单次 PutObject + DeleteObject、签入实际 SHA-256 与 Content-MD5 | 已含 bucket 的 HTTPS endpoint、region、AK/SK、可选临时令牌；publicBaseURL + 编码对象键；支持 `object.delete` |
| OSS | OSS4-HMAC-SHA256、PutObject + DeleteObject、UNSIGNED-PAYLOAD + Content-MD5 | bucket endpoint、bucket、region、AK/SK、可选 STS；publicBaseURL + 编码对象键；支持 `object.delete` |
| COS | XML API PutObject + DeleteObject、HMAC-SHA1、Content-MD5 | bucket endpoint、SecretId/SecretKey、可选临时令牌；publicBaseURL + 编码对象键；支持 `object.delete` |
| 七牛 | 限定 bucket:key 的 HMAC-SHA1 上传凭证，multipart；Qiniu V2 管理凭证删除 | 区域上传 endpoint、bucket、AK/SK；核对返回 key/hash，采用配置公开地址；通过 `rs.qiniuapi.com` 支持 `object.delete` |
| S.EE | POST /api/v1/file/upload，multipart file，原始 API key Authorization | 可选分享 domain；只上传公开文件，返回 data.url 与 file_id |
| Imgur | POST /3/image，multipart image，Client-ID 或 Bearer | 已有 clientID 或 accessToken；返回 data.link 与 id |
| GitHub | Contents API PUT (`json-base64`) + DELETE（JSON `message`/`sha`/`branch`），Bearer PAT | owner/repo/branch、PAT、可选自定义 CDN（保留 jsDelivr `@`）；保存 blob SHA 为 `remoteID` 并支持 `object.delete` |
| Lsky Pro | Lsky Pro v2 `POST /api/v1/upload` + `DELETE /api/v1/images/{key}`，Bearer Token | 图床根地址、Bearer Token、可选 `strategy_id`；返回 `data.links.url` 与 `data.key`，支持 `object.delete` |
| WebDAV | RFC 4918 Basic Auth `PUT` + 可选 `MKCOL` 预检 + `DELETE` | WebDAV 目录 endpoint、publicBaseURL、用户名/密码；逐级创建父目录（最多 16 级）并支持 `object.delete` |
| 自定义 HTTP | 通用 `POST`/`PUT`，支持 `multipart`/`binary`/`json-base64`、多行 JSON 请求头与附加字段 | 自定义 HTTPS 接口、可选密文凭据及占位符、JSON 路径或 `{{path}}` 链接模板提取 |

## S3 兼容

实现依据 [AWS 单块传输签名](https://docs.aws.amazon.com/AmazonS3/latest/developerguide/sig-v4-header-based-auth.html)。测试保留官方 GET 和 PUT 完整签名，其中 PUT 覆盖 `$` 字符编码和自定义签名头。UTF-8 对象键按路径分段编码，保留 `/` 与连续 `/`；不做路径归一化。`.`、`..` 独立段被拒绝，避免 HTTP 栈将其归一化为不同对象。

AWS 示例 endpoint：`https://BUCKET.s3.REGION.amazonaws.com`；R2：`https://ACCOUNT.r2.cloudflarestorage.com/BUCKET`、region `auto`；MinIO：`https://minio.example.com/BUCKET`、region 与服务器配置一致。R2 使用 [官方 S3 API 配置](https://developers.cloudflare.com/r2/api/s3/api/)；不能将私有 S3 API endpoint 当作公开 CDN 域名。HTTPS 基础地址可编码空格、Unicode 和百分号，但拒绝编码斜杠 `%2F`、编码/原始反斜杠，层级必须用原始 `/` 表示。`%252F` 表示字面 `%2F`，保留不变。基址不能有 query、fragment 或用户名密码；当前不支持 IPv6 字面量地址、HTTP 开发端点、预签名上传地址、AWS 特殊目录桶会话或分块上传。

S3 0.1.6 依据 [AWS PutObject](https://docs.aws.amazon.com/AmazonS3/latest/API/API_PutObject.html) 与 [Object Lock 上传要求](https://docs.aws.amazon.com/AmazonS3/latest/userguide/object-lock-managing.html#object-lock-uploading-objects) 补齐 `Content-MD5`：带保留期的上传要求该头或 SDK checksum 头，仅有 `x-amz-content-sha256` 不等价。插件将宿主预计算的 MD5 十六进制先转原始字节，再编码成 Base64，并纳入原有 Signature V4；不上传十六进制文本的 Base64，也不设置保留期。[R2 PutObject 兼容表](https://developers.cloudflare.com/r2/api/s3/api/#implemented-object-level-operations) 同样列出支持 Content-MD5，所以不按服务商分支。独立 Python 固定向量覆盖非 UTF-8 文件字节、Unicode key、非默认端口和临时令牌；本机 HTTP fixture 验证缺头/改字节被拒、正确校验头被接受。该 fixture 不是 AWS，不验证 IAM、Object Lock 策略、TLS 或 URLSession，不能作为真实 AWS Object Lock / R2 上传验收。旧 0.1.5 包保留原字节，排队任务继续固定原版本。

## OSS

依据 [OSS V4 文档](https://help.aliyun.com/en/oss/developer-reference/recommend-to-use-signature-version-4) 和官方 [Python 签名实现](https://github.com/aliyun/alibabacloud-oss-python-sdk-v2/blob/master/alibabacloud_oss_v2/signer/v4.py)、[Swift 签名实现](https://github.com/aliyun/alibabacloud-oss-swift-sdk-v2/blob/master/Sources/OSS/Signer/SignerV4.swift)。即使访问 bucket 专属域名，canonical URI 仍需包含 `/bucket/object`。按文档发送 UNSIGNED-PAYLOAD，并使用宿主预计算 MD5 生成 Content-MD5；凭据派生逐轮使用原始 HMAC 字节。

官方示例存在可复现的不一致：它列出的 `yourAccessKeySecret` 按规定派生得到的 key 以 `8a01ff4e` 开头，而展示的 key 以 `3543b768` 开头。我们验证了文档 canonical request 的完整 SHA-256，以及文档展示的 key 到最终签名这一步；完整签名测试用 Python 标准库独立复算字面示例密钥，输出 `d3694c2d…18590097`。没有为匹配不一致的示例修改签名协议。`tests/reference-vectors.py` 保存独立复算过程。

## COS

依据 [COS 请求签名](https://cloud.tencent.com/document/product/436/7778) 与官方 [JavaScript SDK getAuth](https://github.com/tencentyun/cos-js-sdk-v5/blob/master/src/util.js)。签名的 URI 使用解码后的对象键，网络 URL 使用编码路径。第二次 HMAC 使用第一轮结果的十六进制字符串作为 UTF-8 密钥。测试核对官方 Unicode 路径示例的 canonical SHA-1；文档完整最终签名/密钥已脱敏，额外使用独立 Python 固定向量覆盖 HMAC 流程。

## 七牛

依据 [上传凭证](https://developer.qiniu.com/kodo/manual/upload-token)、[上传策略](https://developer.qiniu.com/kodo/manual/put-policy) 和 [表单上传](https://developer.qiniu.com/kodo/api/1312/upload)。URL-safe Base64 保留 `=` padding。测试包含官方完整 token 向量，另验证 UTF-8 key、scope 与过期时间。上传 endpoint 由用户选择，当前不做地域发现；有效期为准备时钟后 3600 秒，七牛要求上传完成时仍有效。指定 bucket:key 允许覆盖同名对象。

## S.EE 与 Imgur

[S.EE Upload File](https://s.ee/docs/api/UploadFile/) 明确使用 Authorization API key、multipart file、code = 0 成功以及 data.url。本版以该 API reference 的原始 key 形式发送认证；不采用早期 SM.MS 的响应格式、旧域名或 Bearer 假设。返回的 share page、删除凭据不会作为文件直链或 remoteID 储存。当前不支持私有文件短期下载 URL、TUS 大文件流程。

Imgur 当前入口为 [官方 API 文档](https://apidocs.imgur.com/)，其页面在本次文本抓取中不可读；路由和表单字段由仍可检索的 [官方 v3 Image 文档](https://api.imgur.com/endpoints/image) 核实，Client-ID/Bearer 依据 [官方 OAuth 文档](https://api.imgur.com/oauth2)。没有依据旧文档的 10 MB 数字硬编码当前配额。无 OAuth 浏览器授权/refresh 流程；输入 Access Token 过期后需要更换。匿名 deletehash 不在当前 UploadResult 中持久化，远端删除不在本版能力内。

## GitHub、Lsky Pro、WebDAV 与自定义 HTTP

- **GitHub**：使用 [Contents API](https://docs.github.com/en/rest/repos/contents) `PUT /repos/{owner}/{repo}/contents/{path}`，由宿主以 `json-base64` 方式将文件编码至 `content` 字段并附带 `message` 与 `branch`。`finishUpload` 校验返回的 40–64 位十六进制 Git Blob SHA 并存入 `remoteID`，以便 `prepareDelete` 构造带 `message`、`sha`、`branch` JSON 正文的 `DELETE` 请求。未配置自定义 CDN 前缀时返回 `raw.githubusercontent.com` 直链；配置 jsDelivr 等前缀时保留基址路径中的字面 `@` 字符。
- **Lsky Pro**：使用 Lsky Pro v2 `POST /api/v1/upload`（`multipart/form-data`，字段 `file`，可选正整数 `strategy_id`）与 `DELETE /api/v1/images/{key}`，认证使用 `Authorization: Bearer <token>`。`finishUpload` 要求 `status === true`，提取 `data.links.url`（或 `data.url`）并保存 `data.key` 为 `remoteID`。
- **WebDAV**：遵循 RFC 4918 使用 HTTP Basic 认证执行 `PUT` 与 `DELETE`。开启自动建目录且对象键含子目录时，输出按层级排序的 `MKCOL` `preflight` 请求（最多 16 级），由宿主在主 `PUT` 前顺序执行。用户名不允许包含冒号（RFC 7617）。
- **自定义 HTTP**：面向自建或第三方自定义上传 API。允许 HTTPS 端点包含查询参数，支持 `POST` / `PUT` 以及 `multipart`、`binary`、`json-base64` 三种请求体模式。可选密文 `authorization` 字段可通过 `{{authorization}}` 注入自定义请求头（例如 `X-API-Key`），未引用时默认作为 `Authorization` 请求头发送。`responseURLTemplate` 支持安全无原型遍历的 JSON 路径（如 `data.url`、`$.files[0].url`、`data["cdn-url"]`）与单次替换 `{{path}}` 链接模板，最终均由 `resultURL` 验证为合法 HTTPS 链接。

## 仍需真实环境验证

应分别使用各服务测试账号验证：成功响应、Unicode/空格/百分号键名、错误区域/权限、临时令牌、失效签名、图片/非图片限制以及公开域名可访问性。新生成产物仍需在 iOS/macOS QuickJS 宿主回归；真实服务验收需验证 Apple URLSession 的实际请求路径与签名一致。不要把离线协议测试、包校验或本地假响应视为云端联调通过。

## 源码归属

各服务的 canonical request、签名派生链、上传策略和响应判定位于对应 `OfficialPlugins/<service>/*.mjs`；SDK 只提供编码、校验和加密桥接。协议向量直接导入各服务的本地签名模块，独立脚本测试再执行 esbuild 产物。服务升级不应修改另一个服务的签名模块；仅更新实际受影响的插件。
