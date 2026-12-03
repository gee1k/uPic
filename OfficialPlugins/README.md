# uPic 官方插件

十个独立插件：`s3`、`oss`、`cos`、`qiniu`、`github`、`imgur`、`lsky`、`see`、`webdav`、`custom-http`。每个目录自行拥有服务商协议与版本：

- `manifest.json`：声明式原生配置、权限、版本、语言目录与安装入口。
- `locales/en.json` / `locales/zh-Hans.json`：插件自己的中英文名称、描述、字段提示和选项文案。
- `plugin.mjs`：公开 `prepareUpload` / `finishUpload`，支持远端删除的插件同时声明 `object.delete` 并公开 `prepareDelete` / `finishDelete`。
- `signing.mjs` / `json-path.mjs`：需要签名或路径解析的服务自行维护私有模块；仅供本插件使用。
- `plugin.js`：由 esbuild 生成的 ABI 1 普通脚本，只内嵌实际使用的通用 SDK 工具和本服务代码。

插件以 `@upic/plugin-sdk` 导入通用校验、编码、宿主加密包装与 HTTP/JSON 基础检查，不依赖其他官方服务。SDK 内没有提供商签名、上传 token、XML/JSON 成功模型；各服务协议与错误判定仍由对应插件独立维护。源码的 JSDoc 参与严格类型检查；协议向量直接测试各插件的私有模块，生成脚本另做独立 VM/宿主检查。

```sh
npm --prefix PluginSDK ci
npm --prefix PluginSDK run build
npm --prefix PluginSDK run check
npm --prefix PluginSDK run package
```

## 官方插件版本与能力

| 插件 | ID | 当前版本 | 命名能力 | 远端删除 (`object.delete`) | 说明 |
| --- | --- | --- | --- | --- | --- |
| `s3` | `app.upic.s3` | `1.0.0` | `objectKey` | 支持 (`DELETE`) | Cloudflare R2 / Amazon S3 / MinIO 等 S3 兼容存储，保留已签名 `Content-MD5` |
| `oss` | `app.upic.oss` | `1.0.0` | `objectKey` | 支持 (`DELETE`) | 阿里云 OSS V4 签名 |
| `cos` | `app.upic.cos` | `1.0.0` | `objectKey` | 支持 (`DELETE`) | 腾讯云 COS XML API 签名 |
| `qiniu` | `app.upic.qiniu` | `1.0.0` | `objectKey` | 支持 (`POST rs.qiniuapi.com/delete/...`) | 七牛云 Kodo 表单上传 + V2 管理凭证删除 |
| `github` | `app.upic.github` | `1.0.0` | `objectKey` | 支持 (`DELETE` + JSON SHA) | GitHub Contents API (`json-base64` PUT)，支持 jsDelivr 或自定义 CDN 前缀 |
| `imgur` | `app.upic.imgur` | `1.0.0` | `serverAssigned` | 不支持 | Imgur Client-ID / Bearer 图片上传 |
| `lsky` | `app.upic.lsky` | `1.0.0` | `serverAssigned` | 支持 (`DELETE /api/v1/images/{key}`) | 兰空图床 Lsky Pro v2 API，支持可选 `strategy_id` |
| `see` | `app.upic.see` | `1.0.0` | `serverAssigned` | 不支持 | S.EE 公开文件上传 |
| `webdav` | `app.upic.webdav` | `1.0.0` | `objectKey` | 支持 (`DELETE`) | WebDAV Basic 认证 PUT + 可选 `MKCOL` 自动建目录 |
| `custom-http` | `app.upic.custom-http` | `1.0.0` | `serverAssigned` | 不支持 | 通用自定义 HTTP 接口：POST/PUT、JSON 请求头、multipart/binary/json-base64 与 JSON 路径/模板结果提取 |

十个官方插件均声明协议 `2`、`metadata.localization` 与官方 HTTPS + SHA-256 更新源（明文 JSON 元数据位于 `https://plugins.upic.svend.cc/updates/<id>.json`，包含 `{ "id", "version", "packageURL", "sha256" }`；对应 `.upicplugin` 发布包位于 `https://plugins.upic.svend.cc/updates/packages/<id>-1.0.0.upicplugin`），由插件资源提供完整中英文文案；支持远端删除的七个插件额外声明 `object.delete`（说明见 [OBJECT-DELETE.md](../PluginSDK/docs/OBJECT-DELETE.md)）。各插件按自身修改独立发版。打包产物位于 `dist/`，包含 `.upicplugin` ZIP 与本地 `catalog.json`；本地构建不会自动发布到远端。已有归档（包括 [releases/0.1.4](releases/0.1.4)）保留原字节不原地替换。

目录本身可安装，ZIP 包含 `manifest.json`、`plugin.js`，以及 manifest 声明的 `locales/*.json`。源码、Node、SDK、测试不进入用户运行环境；ESM 只用于开发，运行时不加载模块、网络或文件。第三方同样可以使用[独立目录模板与 CLI](../PluginSDK/template/README.md)。

配置由每家 manifest 描述。secret 的可选 `credentialRole` 区分访问 ID 与密钥/令牌，字段名称不强制统一。对象存储与 WebDAV 的 `publicBaseURL` 必须明确配置；成功上传不代表 API 域名可以匿名读取。具体协议依据与限制见[协议说明](../PluginSDK/docs/PROTOCOLS.md)与[兼容性合同](../PluginSDK/docs/COMPATIBILITY.md)。

多语言文案属于插件包，不属于宿主翻译表。manifest 的 `defaultLocale` 为 `zh-Hans`，`localizations` 分别指向 `locales/en.json` 与 `locales/zh-Hans.json`。目录使用 `plugin.name`、`plugin.description`、`fields.<id>.label/help/placeholder` 和 `fields.<id>.options.<value>.label` 键；它们只改变显示副本，不改变字段 ID、选项值、默认值或执行参数。主机语言没有对应资源时，逐键回退到默认语言，再回退到 manifest 内联文案。第三方插件可以使用相同合同自行维护其他语言。
