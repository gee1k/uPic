# uPic 官方插件

十个官方内置插件（`s3`、`oss`、`cos`、`qiniu`、`github`、`imgur`、`lsky`、`see`、`webdav`、`custom-http`）各自维护独立的协议、配置与多语言资源：

- `manifest.json`：服务配置字段、权限范围、能力声明与更新源。
- `locales/en.json` / `locales/zh-Hans.json`：中英文界面文案。
- `plugin.mjs`：导出 `prepareUpload` / `finishUpload`（支持远端删除时额外导出 `prepareDelete` / `finishDelete`）。
- `signing.mjs` / `json-path.mjs`：可选私有协议模块。
- `plugin.js`：由 `@upic/plugin-sdk` 静态打包的独立脚本，仅内嵌实际用到的通用工具。

```sh
npm --prefix PluginSDK ci
npm --prefix PluginSDK run build
npm --prefix PluginSDK run check
npm --prefix PluginSDK run package
```

## 插件一览

下表列出当前源码内置版本。线上版本以[正式目录](https://plugins.upic.svend.cc/registry.json)和对应更新源为准。每个版本独立声明 `minHostVersion`，改动最低要求也要递增插件版本。

| 插件 | ID | 版本 | 最低 uPic | 命名能力 | 远端删除 | 说明 |
| --- | --- | --- | --- | --- | --- | --- |
| `s3` | `app.upic.s3` | `1.2.2` | `2.1.3` | `objectKey` | 支持 | Cloudflare R2 / Amazon S3 / MinIO 等 S3 兼容存储（SigV4 + `Content-MD5` + 可选对象 ACL） |
| `oss` | `app.upic.oss` | `1.1.3` | `2.1.3` | `objectKey` | 支持 | 阿里云 OSS（OSS4-HMAC-SHA256） |
| `cos` | `app.upic.cos` | `1.1.3` | `2.1.3` | `objectKey` | 支持 | 腾讯云 COS（XML API） |
| `qiniu` | `app.upic.qiniu` | `1.1.3` | `2.1.3` | `objectKey` | 支持 | 七牛云 Kodo 表单上传与管理接口删除 |
| `github` | `app.upic.github` | `1.0.5` | `2.1.3` | `objectKey` | 支持 | GitHub Contents API，支持自定义访问地址 |
| `imgur` | `app.upic.imgur` | `1.1.4` | `2.1.3` | `serverAssigned` | 不支持 | Imgur Client ID / Access Token / Refresh Token 与相册图片上传 |
| `lsky` | `app.upic.lsky` | `1.0.5` | `2.1.3` | `serverAssigned` | 支持 | 兰空图床 Lsky Pro v2 API |
| `see` | `app.upic.see` | `1.0.5` | `2.1.3` | `serverAssigned` | 不支持 | S.EE 文件上传 |
| `webdav` | `app.upic.webdav` | `1.0.5` | `2.1.3` | `objectKey` | 支持 | WebDAV Basic 认证 PUT + 可选 `MKCOL` 建目录 |
| `custom-http` | `app.upic.custom-http` | `1.0.5` | `2.1.3` | `serverAssigned` | 不支持 | 自定义 HTTP/HTTPS 接口（POST/PUT、multipart/binary/json-base64、JSON 路径提取） |

所有可填写服务地址的官方插件均支持 HTTP 和 HTTPS。固定的服务 API 及插件更新使用 HTTPS。

十个插件的在线更新元数据托管在 `https://plugins.upic.svend.cc/updates/<id>.json`，旧版读取保留的顶层字段，新版从 `releases` 与顶层中选出最高兼容版本，对应安装包位于 `https://plugins.upic.svend.cc/updates/packages/<id>-<version>.upicplugin`。

在主仓库手动运行一次 **Publish Plugins** 即可发布变更的包、更新索引和两份目录。发布步骤见[应用与插件发布手册](../docs/release/app-and-plugins.md)。协议细节见 [PROTOCOLS.md](../PluginSDK/docs/PROTOCOLS.md)，第三方插件开发见 [PluginSDK](../PluginSDK/README.md) 与 [gee1k/uPic-Plugins](https://github.com/gee1k/uPic-Plugins)。
