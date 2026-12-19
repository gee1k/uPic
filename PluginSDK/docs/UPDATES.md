# 插件发布与在线更新

uPic 插件更新采用 **HTTPS + SHA-256** 校验，直接兼容 **GitHub Releases**、Cloudflare R2 或任意 HTTPS 静态托管。

## 更新元数据格式

在 `manifest.json` 中用 `updateURL` 指向 HTTPS 更新索引。新插件从第一版开始，所有可下载的版本都放在 `releases` 中。

```json
{
  "releases": [
    {
      "id": "com.example.my-plugin",
      "version": "1.0.1",
      "minHostVersion": "2.1.3",
      "packageURL": "https://github.com/example/my-plugin/releases/download/v1.0.1/com.example.my-plugin-1.0.1.upicplugin",
      "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    }
  ]
}
```

- `minHostVersion` 与包内清单一致，指定该版本所需的最低 uPic 应用版本。
- `id`：必须与已安装插件及新包内 `manifest.id` 一致。
- `version`：严格 `major.minor.patch`（无前导零、无 prerelease 后缀），升级必须严格高于当前版本。
- `packageURL`：HTTPS 下载地址，支持最多 5 次 HTTPS 重定向（兼容 GitHub Releases），不支持 `http://`、URL 凭据、`#fragment` 或私网地址（上限 8192 UTF-8 字节）。
- `sha256`：`.upicplugin` ZIP 完整字节的 64 位小写十六进制 SHA-256 摘要。

## 支持多个宿主版本

按三段数字比较版本，`2.10.0` 高于 `2.9.0`。已有旧客户端的更新源在顶层保留一个经过验证的兼容历史包。该包的清单没有最低版本，顶层沿用四字段格式。

```json
{
  "id": "com.example.my-plugin",
  "version": "1.0.1",
  "packageURL": "https://plugins.example.org/my-plugin-1.0.1.upicplugin",
  "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
  "releases": [
    {
      "id": "com.example.my-plugin",
      "version": "1.1.0",
      "minHostVersion": "2.1.3",
      "packageURL": "https://plugins.example.org/my-plugin-1.1.0.upicplugin",
      "sha256": "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789"
    }
  ]
}
```

- 旧客户端只解析顶层四字段，继续获得 `1.0.1`。顶层不能放带最低要求的新包。首次发布就限定宿主时仅有 `releases`，旧客户端无法解析，没有可用更新。
- 新版读取所有候选，过滤超过当前宿主版本的条目，再按插件版本选择最高项。没有比已安装版本更高的兼容项时不会下载。安装时还会核对包内的最低要求与更新声明完全一致。
- 版本号不能重复，所有条目必须属于同一个插件。索引上限 64 KiB。SDK 生成时只保留每个较低宿主范围仍需的最高版本和原有旧客户端入口。
- 已有更新源时，先保存当前线上 JSON，生成时传 `--previous ./previous.json`。缺少该参数时生成的是全新索引，旧客户端的入口和历史回退项不会自动取得。`verify --package` 校验索引中版本最高的包，旧版包需单独保留。

## 社区插件发布步骤

官方插件由主仓库的 **Publish Plugins** 一次发布，详见[发布手册](https://github.com/gee1k/uPic/blob/main/docs/release/app-and-plugins.md)。以下命令适用于独立托管的插件。

1. **构建并打包**（每次公开修改均需递增 `manifest.version`）：
   ```sh
   npx --no-install upic-plugin-build --plugin .
   npx --no-install upic-plugin-package --plugin . --out ./dist
   ```
2. **上传安装包**：将 `./dist/<id>-<version>.upicplugin` 上传至 GitHub Releases 或 Cloudflare R2 / CDN。
3. **生成并校验更新 JSON**（可选，需在 `manifest.json` 中填写 `updateURL`）：
   ```sh
   npx --no-install upic-plugin-update generate \
     --package ./dist/com.example.my-plugin-1.0.1.upicplugin \
     --package-url https://github.com/example/my-plugin/releases/download/v1.0.1/com.example.my-plugin-1.0.1.upicplugin \
     --out ./update.json

   npx --no-install upic-plugin-update verify \
     --metadata ./update.json \
     --package ./dist/com.example.my-plugin-1.0.1.upicplugin
   ```
   > 为防止误覆盖，`generate` 目标文件已存在时默认拒绝写入；更新本地文件时显式传入 `--force`。
4. **发布元数据**：将 `update.json` 部署到 `manifest.json` 声明的 `updateURL`。社区插件可提交至 **[gee1k/uPic-Plugins](https://github.com/gee1k/uPic-Plugins)** 索引。

## 信任、权限审查与原包修复

- 首次信任插件并授权更新源后，宿主绑定其 HTTPS `updateURL`；每次更新均校验 `SHA-256`、包内 `id`/`version`/`minHostVersion`/`updateURL` 与能力声明。
- 第三方插件若新版本扩大了 `allowedHosts`、`endpointFields`、`requiredCapabilities`，或变更 `fields`、`fileSaveCapability`、`publisher`、`updateURL`，即使开启自动更新也会暂停激活并请求用户确认。
- 本地安装包损坏或缺失时，重新导入摘要完全一致的原版本 `.upicplugin` 可原子恢复目录，并保留既有信任与设置。
