# uPic 官方插件

六个独立插件：`s3`、`oss`、`cos`、`qiniu`、`see`、`imgur`。每个目录自行拥有服务商协议与版本：

- `manifest.json`：声明式原生配置、权限、版本、语言目录与安装入口。
- `locales/en.json` / `locales/zh-Hans.json`：插件自己的中英文名称、描述、字段提示和选项文案。
- `plugin.mjs`：公开 `prepareUpload` / `finishUpload`，自行组织请求与确认响应。
- `signing.mjs`：需要签名的服务自行维护规范化、派生链与 token 策略；仅供本插件使用。
- `plugin.js`：由 esbuild 生成的 ABI 1 普通脚本，只内嵌实际使用的通用 SDK 工具和本服务代码。

插件以 `@upic/plugin-sdk` 导入通用校验、编码、宿主加密包装与 HTTP/JSON 基础检查，不依赖其他官方服务。SDK 内没有提供商签名、上传 token、XML/JSON 成功模型；例如七牛的 key/hash、S.EE 的 code、Imgur 的 success/id 与对象存储 XML Error 仍由各插件判断。源码的 JSDoc 参与严格类型检查；协议向量直接测试各插件的私有签名模块，生成脚本另做独立 VM/宿主检查。

```sh
npm --prefix PluginSDK ci
npm --prefix PluginSDK run build
npm --prefix PluginSDK run check
npm --prefix PluginSDK run package
```

当前 S3 版本为 `0.1.8`，OSS / COS / 七牛为 `0.1.7`，S.EE / Imgur 为 `0.1.6`。六者均声明协议 2 与 `metadata.localization`，由插件资源提供中英文文案；四个对象存储插件继续声明 `fileSaveCapability: "objectKey"` 与 `upload.naming`，尊重宿主固定的对象目录和文件名。S.EE / Imgur 仍由服务端决定名称与公开 URL。服务签名算法不变，S3 保留已签名 `Content-MD5`；hooks / JSON ABI 仍为 `1`。

各插件按自身修改独立发版。打包产物位于 `dist/`，包含 `.upicplugin` ZIP 与本地 `catalog.json`；没有因此发布到远端。已有 ZIP 工件保留原字节，不原地替换；包括 [releases/0.1.4](releases/0.1.4) 的冻结归档。旧任务固定版本可继续执行；新任务选择当前可信版本，源码 freshness 正常重建验证。新旧协议共享原有 hook/JSON 接口，说明见 [COMPATIBILITY.md](../PluginSDK/docs/COMPATIBILITY.md) 与[文件保存合同](../PluginSDK/docs/FILE-SAVING.md)。

目录本身可安装，ZIP 包含 manifest、plugin.js，以及 manifest 声明的语言资源。源码、Node、SDK、测试不进入用户运行环境；ESM 只用于开发，运行时不加载模块、网络或文件。第三方同样可以使用[独立目录模板与 CLI](../PluginSDK/template/README.md)。

配置由每家 manifest 描述。secret 的可选 credentialRole 区分访问 ID 与密钥/令牌，字段名称不强制统一。对象存储的 `publicBaseURL` 必须明确配置；成功上传不代表 API 域名可以匿名读取。S3 端点包含 bucket 域名或路径，可支持 Amazon S3、R2、MinIO；请求算法属于 S3 插件，宿主不内置这些服务类型。

本次协议重构的验证以类型检查、离线已知向量、独立脚本和打包测试为主。已有 R2 真机/模拟器联调不能推导其他五家成功，也不能代替新产物的宿主回归。具体协议限制与后续服务验收见[协议说明](../PluginSDK/docs/PROTOCOLS.md)。

多语言文案属于插件包，不属于宿主翻译表。manifest 的 `defaultLocale` 为 `zh-Hans`，`localizations` 分别指向 `locales/en.json` 与 `locales/zh-Hans.json`。目录使用 `plugin.name`、`plugin.description`、`fields.<id>.label/help/placeholder` 和 `fields.<id>.options.<value>.label` 键；它们只改变显示副本，不改变字段 ID、选项值、默认值或执行参数。主机语言没有对应资源时，逐键回退到默认语言，再回退到 manifest 内联文案。第三方插件可以使用相同合同自行维护其他语言。
