# 插件发布与在线更新

uPic 采用轻量的明文 **HTTPS + SHA-256** 更新机制，直接兼容 **GitHub Releases**、Cloudflare R2 或任意 HTTPS 静态托管，无需管理签名私钥。

## 更新元数据格式

在 `manifest.json` 中设置可选字段 `"updateURL"` 指向托管的更新 JSON（如 `https://raw.githubusercontent.com/<owner>/<repo>/main/update.json`）：

```json
{
  "id": "com.example.my-plugin",
  "version": "1.0.1",
  "packageURL": "https://github.com/example/my-plugin/releases/download/v1.0.1/com.example.my-plugin-1.0.1.upicplugin",
  "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
}
```

- `id`：必须与已安装插件及新包内 `manifest.id` 一致。
- `version`：严格 `major.minor.patch`（无前导零、无 prerelease 后缀），升级必须严格高于当前版本。
- `packageURL`：HTTPS 下载地址，安全跟随最多 5 次 HTTPS→HTTPS 重定向（支持 GitHub Releases），严格拒绝 `http://` 降级、URL 凭据、`#fragment`、回环或私网地址（上限 8192 UTF-8 字节）。
- `sha256`：`.upicplugin` ZIP 完整字节的 64 位小写十六进制 SHA-256 摘要。

## 发布步骤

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

- 首次信任插件并授权更新源后，宿主绑定其 HTTPS `updateURL`；每次更新均校验 `SHA-256`、包内 `id`/`version`/`updateURL` 与能力声明。
- 若新版本扩大了 `allowedHosts`、`endpointFields`、`requiredCapabilities`，或变更 `fields`、`fileSaveCapability`、`publisher`、`updateURL`，即使开启自动更新也会暂停激活并请求用户确认。
- 本地安装包损坏或缺失时，重新导入摘要完全一致的原版本 `.upicplugin` 可原子恢复目录，并保留既有信任与设置。
