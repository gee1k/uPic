# 更新发布

uPic 采用轻量的 **HTTPS + SHA-256** 插件更新机制（类似 Bob 插件工作流），完全兼容 **GitHub Releases**、Cloudflare R2 或任意 HTTPS 静态托管服务。插件作者无需生成、保管或轮换任何 Ed25519 私钥或公钥。`dist/catalog.json` 是本地打包清单，不是在线更新端点。

## 格式与信任

在 `manifest.json` 中声明一个可选字段即可启用在线更新检查：

- `updateURL`：发布者控制的 HTTPS 更新元数据地址（例如 GitHub 仓库的 `https://raw.githubusercontent.com/<owner>/<repo>/main/update.json`、GitHub Pages，或官方插件的 `https://plugins.upic.svend.cc/updates/<id>.json`）。

版本采用严格 `major.minor.patch`，每段最多 9 位，没有前导零；当前不支持 prerelease 或 build suffix。`sdkVersion` 是插件协议版本 `1` 或 `2`，与插件版本、SDK 工具库版本分别管理；非空 `requiredCapabilities` 必须使用 `2`，见[兼容性合同](COMPATIBILITY.md)。

`updateURL` 返回明文 `UPicPluginUpdateOffer` JSON：

```json
{
  "id": "com.example.my-plugin",
  "version": "1.0.1",
  "packageURL": "https://github.com/example/my-plugin/releases/download/v1.0.1/com.example.my-plugin-1.0.1.upicplugin",
  "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
}
```

字段说明：

- `id`：必须与已安装插件及 `.upicplugin` 包内 `manifest.json` 的 `id` 完全一致。
- `version`：严格 `major.minor.patch`，自动与手动升级均要求严格高于当前版本。
- `packageURL`：HTTPS 下载地址，直接支持 **GitHub Releases**（uPic 下载器安全跟随最多 5 次 HTTPS→HTTPS 重定向，同时严格拒绝降级到 `http://`、URL 凭据、fragment、回环或私网地址）以及 Cloudflare R2 / CDN 静态直链。
- `sha256`：所下载 `.upicplugin` ZIP 完整字节的 64 位小写十六进制 SHA-256 摘要。

`updateURL` 与 `packageURL` 的原始字符串最多 8192 UTF-8 字节，显式端口必须为 1–65535，禁止包含 URL 凭据（`user:pass@`）或 `#fragment`。发布工具与原生宿主共享同一组边界向量；Unicode 按 UTF-8 字节计数，查询参数保持原样不重排。

### 信任与权限升级保护

- 首次本机信任该插件并授权其更新来源时，uPic 会固定绑定该插件的 HTTPS `updateURL`（十个官方内置插件默认绑定 `https://plugins.upic.svend.cc/updates/<id>.json`）。
- 每次更新下载后，宿主都会严格核对 `.upicplugin` 字节的 `SHA-256 == offer.sha256`、包内 `manifest.id == offer.id`、`manifest.version == offer.version`（且严格递增）、`manifest.updateURL == 已绑定的 updateURL`，以及 `sdkVersion` / `requiredCapabilities` 兼容性。
- 即使开启了自动更新，只要新版本增加了 `allowedHosts`、`endpointFields`、`requiredCapabilities`，或修改了配置 `fields`、`fileSaveCapability`、`sdkVersion`、`publisher` 或 `updateURL`，宿主仍会暂停自动激活并要求用户在权限审查界面明确确认。
- 更换 `updateURL` 或 `publisher` 会撤销旧更新源绑定并关闭自动更新；旧版本会继续保留供已排队任务使用。

## 轻量发布流程（GitHub Releases / R2 / CDN）

在安装了 `@upic/plugin-sdk` 的独立插件工程中（Node 22.13+ 或 Node 24+，工具本身只依赖 Node 内建模块）：

1. 安装依赖、构建并打包 `.upicplugin`：

```sh
npm i -D @upic/plugin-sdk typescript@7.0.2
npx --no-install upic-plugin-build --plugin .
npx --no-install upic-plugin-package --plugin . --out ./dist
```

2. 将 `dist/<id>-<version>.upicplugin` 上传到 **GitHub Releases**（或 Cloudflare R2 / CDN）。

3. （可选）如果插件在 `manifest.json` 中声明了 HTTPS `updateURL`，运行 `upic-plugin-update generate` 生成明文 `{ id, version, packageURL, sha256 }` 元数据：

```sh
npx --no-install upic-plugin-update generate \
  --package ./dist/com.example.my-plugin-1.0.0.upicplugin \
  --package-url https://github.com/example/my-plugin/releases/download/v1.0.0/com.example.my-plugin-1.0.0.upicplugin \
  --out ./update.json
```

`generate` 从 `.upicplugin` 根目录的 `manifest.json` 读取 `id`、`version` 并校验 `updateURL` 与所有声明的语言目录，自动计算完整 ZIP 的 SHA-256，无需手动抄写。为防止误覆盖已有发布文件，目标文件已存在时默认拒绝写入；更新同一本地元数据文件时显式传入 `--force`。

4. 发布前校验元数据格式与对应安装包字节一致：

```sh
npx --no-install upic-plugin-update verify \
  --metadata ./update.json \
  --package ./dist/com.example.my-plugin-1.0.0.upicplugin
```

若仅检查元数据 JSON 结构与 HTTPS `packageURL`，可省略 `--package`。确认无误后，将 `update.json` 发布到 `manifest.json` 所声明的 `updateURL`（例如提交到仓库并指向 `raw.githubusercontent.com`，或随 Release / R2 部署）；CLI 本身不会执行网络上传。

社区插件作者完成发布后，可将插件登记到社区扩展仓库与注册表 [gee1k/uPic-Plugins](https://github.com/gee1k/uPic-Plugins)。在 `gee1k/uPic` 源码仓库内，也可直接调用 `node PluginSDK/scripts/update-metadata.mjs generate|verify ...`。

SDK 的打包 CLI 同样保护已存在的版本工件：相同 `manifest.json` / `plugin.js` / `locales/*.json` 字节产生确定性 ZIP，可以重复打包；内容改变必须递增插件版本。`upic-plugin-package --overwrite` 仅供替换尚未发布的本地开发产物，不会让宿主替换已安装的同版本。

## 恢复本机损坏的安装包

当插件文件缺失或损坏，可重新导入原始版本包。宿主只恢复内容摘要与本机登记值完全一致的原包，以完整临时目录原子替换损坏目录；同版本不同内容仍拒绝，不通过删除旧目录再复制的方式修复。文件系统不支持原子操作或写入失败时，修复失败，既有目录和登记记录保持不变。

精确原包修复不修改信任、权限、更新源授权、停用状态、自动更新开关或固定版本；已撤销的信任不会因修复恢复。修复后的固定旧任务仍需经过完整执行授权。安装一个新的修复版本是另一条路径：新版本无法验证旧 manifest 时，不继承旧版本的更新源授权，也不自动改变旧任务固定的版本。

## 验证边界

`npm --prefix PluginSDK run check` 运行 `upic-plugin-update` CLI 测试、完整 tarball 消费者集成测试、GitHub Releases / R2 HTTPS URL 向量、包字节篡改检测、非法 URL/路径校验及 `--force` 覆盖保护测试。离线测试通过不代表线上 HTTPS 托管、远端 CDN 缓存与真机更新流程已经验收。
