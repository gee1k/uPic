# uPic 应用与插件发布手册

**发布官方插件只需一次操作。** 在 `gee1k/uPic` 选择 **Actions → Publish Plugins → Run workflow → main**。这会发布该提交中所有变更的官方插件、更新索引和公开目录。先确认这些内容都可以公开。日常提交由 CI 验证，发布前无需手工准备目录 PR 或逐个上传文件。

## 工作流和触发条件

| 工作流 | 何时运行 | 结果 |
| --- | --- | --- |
| [uPic / ci.yml](../../.github/workflows/ci.yml) | push、PR、手动 | 验证 SDK、插件包、发布逻辑、本地化和 Swift 测试，构建未签名的 macOS 与 iOS 模拟器应用。产物保存在 Actions |
| [uPic / Publish Plugins](../../.github/workflows/plugin-artifacts.yml) | 仅手动，限 main | 发布有变化的官方插件包与更新索引，自动提交 `uPic-Plugins/registry.json` 并同步 R2 |
| [uPic / publish-sdk.yml](../../.github/workflows/publish-sdk.yml) | 推送 `sdk-v*` 标签，或手动 | 标签版本必须匹配 `PluginSDK/package.json`。标签和手动 `dry_run=false` 发布 npm 包。手动默认仅验证和打包 |
| [uPic-Plugins / validate.yml](https://github.com/gee1k/uPic-Plugins/blob/main/.github/workflows/validate.yml) | push 到 main、PR、手动 | 验证目录、模板、社区插件及摘要。自动同步目录的提交也会触发校验 |

**应用发行**走 [Xcode、TestFlight 和 App Store Connect](app-store-connect.md)。[project.yml](../../project.yml) 将当前提交的 `OfficialPlugins/<slug>/` 资源复制进应用及相应扩展。构建时无需下载线上插件，上传应用或通过审核也不会修改在线插件。只发应用时无需运行插件发布。

**官网** [uPic-Website](https://github.com/gee1k/uPic-Website) 的下载链接目前来自 `src/i18n/{zh-Hans,en-US}.ts`。如需变更官网展示，单独更新并验证两个语言版本。官网部署、[生态集成](https://github.com/gee1k/uPic-Integrations/tree/main/.github/workflows) 与上述四个工作流独立。

## 每个插件版本如何声明兼容性

```json
{
  "version": "1.2.2",
  "minHostVersion": "2.1.3",
  "requiredCapabilities": ["upload.naming", "metadata.localization", "object.delete", "config.presets"]
}
```

- `version` 是插件版本。`minHostVersion` 是能运行这个包的最低 uPic 应用版本。两者均使用三段数字。每次修改插件内容或最低要求都要递增插件版本，包括已随 TestFlight 分发的包。同一 ID 和版本的文件内容永久固定。
- 插件修复不依赖新宿主时保留原最低要求。引入新依赖时提高最低版本，同时在 `requiredCapabilities` 声明实际用到的[原生能力](../../PluginSDK/docs/COMPATIBILITY.md)。构建应用时，内置包的最低要求必须满足 `project.yml` 中的 `MARKETING_VERSION`。
- 插件可以早于新版应用上架。假设插件 1.3.0 要求 uPic 2.2.0，而 1.2.2 要求 2.1.3。运行 uPic 2.1.3 的用户仍能更新至 1.2.2，升级应用后再获得 1.3.0。新包与公开目录在插件发布时即可下载。
- 应用通过各插件的 `updateURL` 检查更新，按应用版本筛选可用的最高插件版本。应用版本无法区分平台和同一版本的不同 Build。若两端能力有差别，宿主会在安装和运行时拒绝缺少能力的包。应以目标平台都具备依赖的最低版本为准。
- npm 包 `@upic/plugin-sdk` 的版本仅用于开发工具依赖。新清单从 SDK 0.17.0 开始直接声明最低应用版本。已安装的旧包可原样使用。

## 首次切换

1. 先把支持新字段的 SDK 发布到 npm，再合入对应的 [uPic-Plugins](https://github.com/gee1k/uPic-Plugins) 校验脚本、模板和 Schema。该仓库保留已发布的包地址与摘要。新版目录由发布工作流生成。
2. 在 `gee1k/uPic` 配置 Actions secrets。保留 `R2_ACCOUNT_ID`、`R2_BUCKET`、`R2_ACCESS_KEY_ID`、`R2_SECRET_ACCESS_KEY`。新增 `UPIC_PLUGINS_TOKEN`，仅授权 `gee1k/uPic-Plugins` 的 Contents 读写，确保凭据所属账户可按分支规则推送 main。主仓库默认令牌仅有读取权限。
3. 验收包含新版选择逻辑的应用构建。2.0.0 至 2.1.2 以及 2.1.3 Build 142 / 143 只读取更新 JSON 顶层四字段。发布程序用[已核验的历史包](../../Scripts/legacy-plugin-releases.json)固定这个入口，避免向 2.0 用户推荐依赖新能力的版本。已经安装更高版本的用户不会降级。不要删除这些包，也不用随新版本滚动修改此文件。
4. 此后每次发布都沿用同一个工作流。新包进入 `releases`，保留各宿主版本仍需的最高可用版本。格式与社区插件自托管示例见[更新索引](../../PluginSDK/docs/UPDATES.md)。

## 验证与发布

从主仓库运行以下本地检查。测试使用隔离存储，无需任何线上凭据。

```sh
npm --prefix PluginSDK ci
npm --prefix PluginSDK run check
npm --prefix PluginSDK run package
python3 PluginSDK/tests/reference-vectors.py
node --test Scripts/Validation/plugin-release.test.mjs
python3 Scripts/check-localization.py --report-unlocalized
swift test --package-path Packages/UPicKit --no-parallel
```

检查 [官方插件表](../../OfficialPlugins/README.md) 和所有待发布变更。获准后在 main 运行一次 **Publish Plugins**。

1. 工作流打包全部插件，保存 `official-packages`。无发布凭据的任务从公共仓库 main 读取目录，按同一批制品生成并校验 `plugin-directory`，保留社区条目。
2. 发布任务核对目录与包内清单、版本、下载地址、历史包和 SHA-256，检查公共仓库是否已变化。预检失败不会写入线上数据。
3. 依次上传缺少的不可变包、合并后的 `updates/<id>.json`，逐项回读。使用普通 Git 推送同步公共仓库的 `registry.json`，最后把同一份文件写到 R2 根目录。相同内容跳过。只有社区目录变化时，流程只同步有差异的文件。
4. Git 和 R2 无法一次性回滚。中断后检查日志，在原提交重跑即可补齐剩余内容。若公共仓库在执行期间变更，核对变更后重跑整个工作流以重新生成目录。遇到同版本不同摘要须递增插件版本。严禁覆盖历史包、强推目录或直接上传候选索引。

## 核对公网结果

索引和目录的缓存时间为 300 秒。核对两份目录、索引中最高版本及其最低 uPic 版本，再用实际下载的包验证摘要。以下以 S3 为例。

```sh
base=https://plugins.upic.svend.cc
id=app.upic.s3
dir="$(mktemp -d)"
curl -fsS "$base/updates/$id.json" -o "$dir/index.json"
curl -fsS "$base/registry.json" -o "$dir/registry.json"
curl -fsS https://raw.githubusercontent.com/gee1k/uPic-Plugins/main/registry.json -o "$dir/github.json"
cmp "$dir/github.json" "$dir/registry.json"
jq --arg id "$id" '.plugins[] | select(.id == $id) | {version,minHostVersion,sha256,packageURL}' "$dir/registry.json"
jq '{version,releases}' "$dir/index.json"
curl -fsS "$(jq -r '.releases[0].packageURL' "$dir/index.json")" -o "$dir/package.upicplugin"
node PluginSDK/scripts/update-metadata.mjs verify --metadata "$dir/index.json" --package "$dir/package.upicplugin"
```
