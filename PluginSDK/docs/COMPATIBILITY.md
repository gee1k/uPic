# 插件协议与运行时能力

SDK 0.15.1，核查日期 2026-12-03。`sdkVersion` 是 manifest 的协议版本，不是 npm 版本、App 营销版本或功能数量。原生宿主支持协议 1、2；协议 2 增加可靠的运行时能力门禁，继续使用相同的同步 `prepareUpload(ctx)` / `finishUpload(ctx)`、JSON 字段，原有 crypto 位置参数保持兼容；新原语使用命名选项对象。

## 声明和拒绝规则

需要新增宿主功能时，在完整 manifest 中配置：

```json
{
  "sdkVersion": 2,
  "requiredCapabilities": ["crypto.sha384", "crypto.sha512"]
}
```

`requiredCapabilities` 为可选字符串数组。缺失、null 或空数组表示无额外要求；非空数组必须使用协议 2。列表最多 32 项，不允许重复；每项最多 64 ASCII 字节，格式为点分隔的小写标识符。名称区分大小写，不接受空白、通配符或别名。

| 当前能力名称 | 宿主保证 |
| --- | --- |
| `crypto.sha384` | SHA-384 digest 和 HMAC；沿用 UTF-8 消息、`utf8` / `hex` / `base64` key 与 `hex` / `base64` 输出 |
| `crypto.sha512` | SHA-512 digest 和 HMAC；编码合同同上 |
| `crypto.randombytes` | Security 安全随机字节，1–1024 字节；[参数与限制](KEY-MATERIAL.md) |
| `crypto.hkdf.sha256` | CryptoKit RFC 5869 HKDF-SHA256，显式编码、小数据上限；[参数与限制](KEY-MATERIAL.md) |
| `crypto.rsa.pkcs1v15.sha256` | Security 固定 RSA PKCS#1 v1.5/SHA-256，2048–4096 位、单个未加密 PEM；[合同](RSA.md) |
| `crypto.aes.gcm` | CryptoKit AES-GCM 加密/认证解密；12 字节 nonce、16 字节 tag、小数据上限；[合同](AEAD.md) |
| `crypto.chacha20poly1305` | CryptoKit IETF ChaCha20-Poly1305 加密/认证解密；同上限、32 字节 key；[合同](AEAD.md) |
| `crypto.bytes` | 显式编码的小数据 digest / HMAC，包含 SHA-512、SHA-384、SHA-256、SHA-1、MD5 五种算法，每项输入最多 32768 解码字节；[合同](BINARY-CRYPTO.md) |
| `crypto.ecdsa.p256.sha256` | CryptoKit 固定 P-256/SHA-256 签名及验签，显式 DER/P1363、单 PEM、32 KiB 消息；[合同](ECDSA.md) |
| `crypto.pbkdf2.sha256` | CommonCrypto PBKDF2-HMAC-SHA256，显式迭代次数、32 KiB 输入、1–64 字节输出、最多100万个 HMAC 轮次；[合同](PBKDF2.md) |
| `upload.naming` | 入队时固定的上传 basename / 对象键；由 manifest `fileSaveCapability` 声明服务支持范围；[合同](FILE-SAVING.md) |
| `config.multiline` | text / secret 字段的原生多行编辑与原样保存；必须同时设置字段 `multiline: true` 才启用；[合同](MULTILINE.md) |
| `metadata.localization` | 插件包自己的可选静态显示文案目录；必须声明有效默认语言与 `localizations`；[合同](LOCALIZATION.md) |
| `object.delete` | 可选远端对象删除钩子 `prepareDelete(ctx)` / `finishDelete(ctx)`；仍受原 `allowedHosts` 与 `endpointFields` 约束；[合同](OBJECT-DELETE.md) |

协议 1 已有的 SHA-256 / SHA-1 / MD5、UTF-8 Base64、文件与 multipart 请求属于基础合同，不需要额外名称。当前没有其他 ECDSA 曲线/摘要、RSA-PSS、AES-CBC、XChaCha20、其他 PBKDF2 摘要/scrypt/Argon2、JWK 或 OAuth 能力名称，也没有借声明启用这些实现。未知名称明确拒绝，不能当作可忽略提示。

## 为什么需要协议 2

旧宿主采用 Codable 解码，未知字段会被忽略。只加 `requiredCapabilities` 或 `minHostVersion` 可选字段，不能阻止旧 App 继续执行。旧宿主现有校验严格要求 `sdkVersion == 1`；要求新增能力的包使用 2，能够利用这项既有检查在安装时拒绝。它可能显示旧版本的通用“不支持的 manifest 或 SDK 版本”提示，而不是新版的详细提示。

新宿主在读取目录或 ZIP 时同时校验协议和能力，再保存安装记录。读取固定任务版本、prepare、finish，以及复用 prepared checkpoint 前的执行授权都重新读取并验证安装字节。缺失能力返回“请更新 uPic”错误，不运行脚本或开始网络请求；未通过的更新不会替换已经可信的旧版本。

这项门禁面向作者**明确声明**的依赖。构建器不通过静态猜测任意函数调用或动态算法名来补写 manifest；插件作者必须列出所有实际需要的新增能力。未声明依赖的旧协议包不能因此获得兼容性保证。宿主仍在 crypto 调用处拒绝未实现算法。

`multiline: true` 是 manifest 中明确可检查的依赖：构建器和宿主都要求协议 2 且包含 `config.multiline`，遗漏即拒绝。支持协议 2 但早于多行功能的宿主按未知能力拒绝，协议 1 宿主按版本拒绝；不会把多行私钥静默交给旧单行编辑器。`multiline` 仅可用于 text / secret；省略或 null 与旧字段相同，false 保留单行行为。

## 信任、权限与更新

能力名称不增加网络白名单、文件访问或信任。手动安装的包即使冒用官方 ID 或发布者名称，也保持未信任；自动信任仍来自 App Bundle 中由调用方明确传入的内置包目录。

升级改变协议版本、新增所需能力或改变有效 `fileSaveCapability`，会进入已有升级审查流程；能力重排或删除本身不触发新增能力审查。其他配置和网络权限变化仍独立检查。能力只是兼容性条件，不是新增权限提示；即使用户同意升级，也不能绕过缺少原生能力的拒绝。

已冻结的官方 0.1.4 ZIP 仍为协议 1，使用基础算法，原字节归档保留。官方 0.1.5 引入 SDK 0.9.0 的 URL 校验；随后仅 S3 升至 0.1.6 增加已签名的 Content-MD5，当时其他五家仍为 0.1.5。SDK 0.13.0 的文件保存声明使 S3 升至 0.1.7、OSS / COS / 七牛升至 0.1.6，并要求协议 2 的 upload.naming；S.EE / Imgur 仍为协议 1 的 0.1.5，旧包全部保留。版本更新不靠跳过 freshness 或特例 SDK 源码保持旧包。第三方迁移时同样增加自身插件版本，避免替换已安装同版本的内容；App、SDK、插件继续独立管理版本。

SDK 0.14.0 的插件语言目录曾使首批六个官方包演进至 `0.1.6–0.1.8`；当前十个官方插件（S3、OSS、COS、七牛、S.EE、Imgur、GitHub、Lsky Pro、WebDAV、自定义 HTTP）统一为 **`1.0.0`**，均使用协议 `2` 并启用 `metadata.localization`（其中部分按需启用 `upload.naming`、`object.delete` 与 `config.multiline`）。内联默认文字和旧版本归档继续保留；第三方仅在启用对应特性时增加能力声明并升级自己的插件版本。

## 安装库故障隔离与修复

`PluginCatalog.inventory()` 分别返回可读取、摘要一致且协议兼容的 `packages` 和按 ID / 版本标识的 `issues`。诊断含类型化的 `PluginFailure` 与中文短提示；不会将原始 NSError、私有路径或文件内容显示给用户。`list()` 只列出健康包，`listInstalledVersions(for:)` 只检查指定插件。库存中的包仍可能未信任或已停用；库存检查不授予执行权限。

某个已登记版本发生 manifest 损坏、脚本缺失、摘要变化或当前宿主不支持其协议/能力时，不再隐藏其他健康插件。启动时各个 App 内置包使用独立的候选安装状态，失败包不提交部分信任或更新来源变更；健康包继续初始化。整体 catalog 索引损坏、无法锁定目录、磁盘写入失败仍明确抛错，不会被当作正常空库。

版本选择和执行保持严格。默认解析遇到损坏的最新可信版本仍报错，显式固定版本损坏或缺失也不会自动退回另一个版本；用户可以明确选择已安装且可信的健康版本。已有任务继续要求自己固定的原始版本，prepare / finish / checkpoint 的完整执行授权不变。

文件缺失或损坏时，可重新导入原始版本包：只有内容摘要与本机原登记值完全一致，宿主才以完整临时目录原子恢复该版本。同版本不同内容仍拒绝；失败时不改变原目录或登记状态。精确原包恢复保留信任、权限、更新来源、停用状态、自动更新设置和固定版本；撤销过的信任不会恢复。修复后的旧任务继续使用自己的固定版本并通过完整执行授权。详见[原包修复](UPDATES.md)。

也可手动安装一个新的、内容完整的修复版本。若旧可信 manifest 无法核实，宿主移除该插件的更新来源授权并关闭自动更新，保留已撤销标记；即使新包声明相同更新地址，也不会自动重新绑定。信任新版本与重新确认更新来源是不同操作，新包不改变旧任务引用的版本。宿主不会自动删除旧损坏包。

## 作者工具和验证范围

`bundlePlugin`、单插件 CLI、ZIP 校验与更新元数据工具共享同一份协议/能力声明检查。类型 `UPicRuntimeCapability` 仅暴露已实现名称；JSDoc 检查不能替代 JSON manifest 校验。运行时仍由 Swift 独立验证，不把 Node 工具当作安全边界。

协议 1 的源码生成格式与 banner 保持 0.3.0 的确定性输出，以免工具元数据变化重写已冻结安装包；当前 SDK 工具版本从 package.json 读取。协议 2 使用新 banner，运行接口仍兼容 hook ABI 1。

回归覆盖旧 manifest 解码、协议 1 / 2 的真实 QuickJS 调用、未知/重复/超长能力拒绝、能力要求与信任/网络权限相互独立、更新升级审查和 checkpoint 授权复查。旧 App 的拒绝依据已核查的 `sdkVersion == 1` 实现；没有运行历史 App 二进制，也没有据此宣称完成真实设备自动更新验收。

## 独立工程与平台边界

独立插件工程可直接通过 `npm install --save-dev @upic/plugin-sdk` 安装 SDK（完整流程见[模板说明](../template/README.md)），无需克隆 `gee1k/uPic`；如需测试未发布的 SDK 源码变更，仍可在 `PluginSDK/` 运行 `npm pack` 生成本地 tarball 安装。所需 Node 范围是 22.13 及以上的 22.x，或 24 及以上。已安装包包含 `src/`、生成的 `.d.mts`、`types.d.ts`、`template/`、`examples/`、作者脚本（含 `upic-plugin-build`、`upic-plugin-package`、`upic-plugin-update` 三个 CLI）与文档，不包含仓库测试、Python/OpenSSL oracle、顶层 TypeScript 配置或 `OfficialPlugins/`。第三方插件可在社区扩展仓库与注册表 [gee1k/uPic-Plugins](https://github.com/gee1k/uPic-Plugins) 发布与登记。

| 使用位置 | 正确入口 |
| --- | --- |
| 独立插件工程 | 模板 `tsconfig.json` + 自己安装的 TypeScript；`npx --no-install tsc --project tsconfig.json`，然后 `npx --no-install upic-plugin-build --plugin .`、`npx --no-install upic-plugin-package --plugin . --out ./dist` 与可选的 `npx --no-install upic-plugin-update generate ...` |
| 已安装的合成示例 | 将 `examples/<name>/manifest.json` 和 `plugin.mjs` 复制到自己的工程，同时复制 `template/tsconfig.json`；按模板安装依赖并执行同样命令，不直接修改 `node_modules` |
| SDK 源码仓库 | `npm ci` 后运行 `npm run check`；独立 Python/OpenSSL 校验从该目录的 `tests/` 运行；省略 `--plugin` 才表示构建仓库的官方集合 |

插件源码仅支持本目录内静态 `.mjs` 模块与 `@upic/plugin-sdk` 根导入。不支持任意 npm 包、SDK 内部子路径、JSON/TypeScript 源码导入、动态加载、Node/浏览器 API。安装 SDK 不会向 Node 注入 `uPic`；调用原生 crypto 的 hook 必须由 uPic 宿主执行，CLI 也没有插件执行/网络模拟命令。纯 JS 编码工具可以处理内存数据，但类型检查和成功打包不能验证真实服务的请求与认证。

本轮独立 tarball 工作流在 macOS 验证；未执行 Windows / Linux 消费者验收，不宣称这些平台已通过。文档 shell 示例按 macOS/POSIX 写法给出。Node 工具用于开发机，实际插件运行于最低 iOS 26 / macOS 26 的 uPic App 中；用户设备不安装 Node/npm。iOS 的分享或后台上传生命周期由 App 管理，插件不能用 Promise、定时器或自行网络请求延长执行。
