# 官方插件协议参考

十个官方内置插件各自维护独立的协议与签名模块，SDK 仅提供通用的编码、校验与加密原语。S3 兼容插件支持可选对象 ACL 覆盖（默认遵循存储桶策略，不发送 `x-amz-acl`）。

用户填写的上传地址和公开访问地址均支持 HTTP 和 HTTPS。上传、预检和删除请求使用配置中的协议、主机和端口。GitHub、Imgur、S.EE 的固定 API 和七牛的管理接口使用 HTTPS。

| 插件 | 上传 / 删除协议 | 配置要点 |
| --- | --- | --- |
| **S3 兼容** | AWS Signature V4 `PutObject` + `DeleteObject`（含 `x-amz-content-sha256`、`Content-MD5` 与可选 `x-amz-acl`） | 含 bucket 的 HTTP/HTTPS Endpoint、Region、AK/SK、可选对象 ACL 与临时令牌、公开域名（HTTP/HTTPS） |
| **阿里云 OSS** | OSS4-HMAC-SHA256 `PutObject` + `DeleteObject`（`UNSIGNED-PAYLOAD` + `Content-MD5`） | Bucket Endpoint、Bucket、Region、AK/SK、可选 STS、公开域名 |
| **腾讯云 COS** | XML API `PutObject` + `DeleteObject`（HMAC-SHA1 + `Content-MD5`） | 含 APPID 的 Bucket Endpoint、SecretId/SecretKey、可选临时令牌、公开域名 |
| **七牛云 Kodo** | `bucket:key` 限定上传凭证表单上传 + Qiniu V2 管理凭证删除（按上传区域使用 `rs-<region>.qiniuapi.com`，华东 z0 和自定义域名使用 `rs.qiniuapi.com`） | 区域上传域名、空间名、AK/SK、公开域名 |
| **S.EE** | `POST /api/v1/file/upload`（`multipart`，原始 API Key `Authorization`） | API Key、可选分享域名；返回接口直链 `data.url` |
| **Imgur** | `POST /3/image`（`multipart`，仅 `image/*`，`Client-ID` 或 `Bearer`） | Client ID（匿名）或 Access Token（账号） |
| **GitHub** | Contents API `PUT`（`json-base64`）+ `DELETE`（JSON `message`/`sha`/`branch`），`Bearer` PAT | Owner/Repo/Branch、PAT、可选 jsDelivr/自定义 CDN（保留 `@`） |
| **兰空图床 Lsky Pro** | Lsky Pro v2 `POST /api/v1/upload` + `DELETE /api/v1/images/{key}`，`Bearer` Token | 站点根地址、API Token、可选正整数 `strategy_id` |
| **WebDAV** | RFC 4918 HTTP Basic `PUT` + 可选多级 `MKCOL` 预检（最多 16 级）+ `DELETE` | 目标目录地址、公开域名、用户名（不可含冒号）/密码 |
| **自定义 HTTP** | 通用 `POST`/`PUT`，支持 `multipart` / `binary` / `json-base64`、自定义 JSON 头与附加字段 | 接口地址（允许 query）、可选密文凭据、JSON 路径或 `{{path}}` 模板 |

## 各服务实现依据

- **S3 兼容**：依据 [AWS SigV4 单块签名](https://docs.aws.amazon.com/AmazonS3/latest/developerguide/sig-v4-header-based-auth.html) 与 [Object Lock `Content-MD5` 要求](https://docs.aws.amazon.com/AmazonS3/latest/userguide/object-lock-managing.html#object-lock-uploading-objects)。将预计算 MD5 十六进制转为原始字节后 Base64 编码并纳入签名，兼容 AWS S3、Cloudflare R2（region 填 `auto`）与 MinIO。UTF-8 对象键分段编码，拒绝 `.` / `..` 与基址中的 `%2F` / `%5C` / `\`。
- **阿里云 OSS**：依据 [OSS V4 签名文档](https://help.aliyun.com/en/oss/developer-reference/recommend-to-use-signature-version-4) 与官方 Python/Swift SDK。Canonical URI 始终包含 `/bucket/object`，发送 `UNSIGNED-PAYLOAD` 与 `Content-MD5`。（注：阿里云文档示例的中间派生密钥展示值与字面密钥复算值不一致，`tests/reference-vectors.py` 按规范使用 Python 独立复算验证。）
- **腾讯云 COS**：依据 [COS 请求签名](https://cloud.tencent.com/document/product/436/7778) 与 `cos-js-sdk-v5`。签名 URI 使用解码对象键，网络 URL 使用编码路径，第二轮 HMAC 使用第一轮十六进制字符串作为 UTF-8 密钥。
- **七牛云 Kodo**：依据 [上传凭证](https://developer.qiniu.com/kodo/manual/upload-token) 与 [表单上传](https://developer.qiniu.com/kodo/api/1312/upload)。URL-safe Base64 保留 `=` 补位，上传凭证有效期 3600 秒，scope 指定 `bucket:key` 允许同名覆盖。
- **S.EE 与 Imgur**：S.EE 依据 [S.EE Upload File](https://s.ee/docs/api/UploadFile/) 直接在 `Authorization` 发送原始 API Key，校验 `code === 200` 并返回 `data.url`。Imgur 依据 [v3 Image API](https://api.imgur.com/endpoints/image) 与 [OAuth 文档](https://api.imgur.com/oauth2)，仅上传图片，不支持 OAuth 自动续期或远端删除。
- **GitHub**：依据 [Contents API](https://docs.github.com/en/rest/repos/contents) 以 `json-base64` 提交文件，将 40–64 位十六进制 Blob SHA 存为 `remoteID` 供远端删除使用；未设自定义 CDN 时输出 `raw.githubusercontent.com` 直链。
- **Lsky Pro**：调用 v2 接口，校验 `status === true`，提取 `data.links.url`（或 `data.url`）与 `data.key`。
- **WebDAV**：遵循 RFC 4918 与 RFC 7617，开启建目录且路径含子目录时按层级顺序生成 `MKCOL` `preflight` 请求。
- **自定义 HTTP**：支持 `{{authorization}}`、`{{filename}}`、`{{objectKey}}`、`{{mimeType}}` 占位符；未在自定义头或附加字段引用 `{{authorization}}` 时，自动作为 `Authorization` 请求头发送。结果提取支持无原型遍历的 JSON 路径与 `{{path}}` 模板，最终经 `resultURL` 校验。
