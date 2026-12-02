# Magpie 插件与 uPic 脚本方案

2026 年 10 月 2 日，根据作者提供的 `magpie-community/plugins` 调查。结论是：作者描述的是脚本插件；更适合 uPic 的方案是“声明式原生配置表单 + JavaScript 图床逻辑 + 明确的宿主能力”。纯声明式 HTTP 模板会限制多步认证和协议演进，不再作为当前首选建议。作者随后已接受共同 SDK 的受控范围及目录外安装，见[决策记录](../adr/0001-portable-script-plugins.md)。

## 调查基线

只读浅克隆到临时目录，固定 commit 为 `bd5e91ee00cd02d1f4293df2d95af1ceb303ecba`。没有安装依赖、加载插件或执行仓库脚本。仓库 README 明确链接到 `usemagpie.ai`，并说明这些是可在 OpenCode 和 Magpie 中运行的 provider 插件，身份关联有直接来源。

## 声明式与脚本的差别

| 方面 | 纯声明式请求插件 | 脚本插件 |
| --- | --- | --- |
| 作者提供 | 上传 URL、method、字段、结果路径等描述 | 按标准入口编写 JavaScript 逻辑 |
| 多步流程 | 只能组合宿主已定义的步骤 | 可编写条件、循环、临时凭据获取、签名和响应转换 |
| 变化的处理 | 超出描述语言能力通常需要更新宿主 | 使用既有 SDK 能力的新逻辑可以独立更新插件 |
| 仍有的限制 | 描述语言及宿主能力 | 宿主暴露的能力、资源预算与发行要求 |

具体例子：单次 multipart 上传可以描述为“向某 URL 发 POST，文件字段为 file，成功链接位于 data.url”。如果服务要求“先请求临时凭据，再规范化参数并计算签名，最后根据返回码刷新凭据或解析不同响应”，脚本更容易表达。

“脚本自由编写逻辑”不必等同“能够读取整块磁盘或执行任意系统命令”。插件语言、宿主 SDK、权限和包的安装方式是四个分别设计的事情。

## Magpie 仓库的实际模式

该版本包含 11 个 npm 包。每包的 `package.json` 有独立 name/version、`type: module` 和 `main: ./index.mjs`。入口是异步插件函数，返回 `auth`、`config`、`provider` 等 hooks。脚本能调用请求、处理认证、刷新 token，并通过 `client.auth.set` 保存认证结果。[包规范](https://github.com/magpie-community/plugins/blob/bd5e91ee00cd02d1f4293df2d95af1ceb303ecba/README.md#L43)

三个例子表明它并不是固定 HTTP 参数表：

- **Qoder** 用 JavaScript 组织认证、请求签名和响应转换，并调用 Node crypto；凭据刷新包含异步串行协调。[签名代码](https://github.com/magpie-community/plugins/blob/bd5e91ee00cd02d1f4293df2d95af1ceb303ecba/packages/qoder/index.mjs#L56)、[hooks](https://github.com/magpie-community/plugins/blob/bd5e91ee00cd02d1f4293df2d95af1ceb303ecba/packages/qoder/index.mjs#L998)
- **ZCode** 在脚本中声明 `prompts`、select、options，由宿主消费这些输入描述。插件源码没有展示宿主如何渲染，因此只能据此确认输入声明与逻辑分离，不能断言它使用 SwiftUI。[输入项](https://github.com/magpie-community/plugins/blob/bd5e91ee00cd02d1f4293df2d95af1ceb303ecba/packages/zcode/index.mjs#L1153)
- **Kiro** 导入 `node:fs`、`node:child_process`，读取第三方文件或 SQLite，甚至执行 CLI。这类桌面运行能力不能直接当成 uPic 两端共同 SDK。[导入与说明](https://github.com/magpie-community/plugins/blob/bd5e91ee00cd02d1f4293df2d95af1ceb303ecba/packages/kiro/index.mjs#L19)

它通过 `registry.json` 展示市场目录，npm 包独立发布。README 表述的每几小时刷新是市场目录刷新，不足以证明已安装插件自动升级、回退或签名验证的具体实现。[目录说明](https://github.com/magpie-community/plugins/blob/bd5e91ee00cd02d1f4293df2d95af1ceb303ecba/README.md#L93)、[独立发布脚本](https://github.com/magpie-community/plugins/blob/bd5e91ee00cd02d1f4293df2d95af1ceb303ecba/scripts/publish.sh#L9)

该插件库没有提供完整宿主实现，不能从它推断进程隔离、硬资源限制、权限强制执行、token 加密存储或审核结果。README 中测试脚本所说的 sandbox HOME 是测试目录隔离，不能等同插件安全沙箱。

## uPic 的候选设计

以下是设计建议，尚不是实现或最终 SDK。

| 部分 | 职责 |
| --- | --- |
| 插件描述 | 稳定 ID、版本、最低 SDK、平台、配置 schema、权限、升级来源 |
| 原生配置表单 | 插件声明字段、选项和验证要求，uPic 使用 SwiftUI 原生组件渲染 |
| JavaScript 逻辑 | 认证流程、请求准备、参数规范化、签名组合、响应解析、配置迁移 |
| uPic 宿主 SDK | 网络、限定文件引用、密码学基础能力、授权凭据操作、插件自身状态、脱敏日志 |
| uPic 上传引擎 | 文件体、持久化队列、进度、取消、后台 URLSession、恢复和历史 |

开发者可以使用 TypeScript，发布时打包为 JavaScript。允许使用可打包且不依赖 Node 的纯 JS 库是候选能力；手机端不运行 npm install 或任意安装脚本。同一个插件包面向两端同一 SDK，不要求作者分别写 Swift 与两套 UI。

脚本逻辑修复、请求变化、已有密码学基础能力可组合出的签名调整，可通过插件升级交付。新增宿主能力仍可能要求更新 App；“脚本插件”不等于永远不需要升级运行时。

建议以准备请求和解析响应等短阶段定义 hooks。插件可在准备阶段请求临时凭据，但实际大文件传输交给宿主。宿主持久化插件版本、配置 revision、文件引用、签名有效期和任务状态；App 重启后重新进入定义好的阶段，不能假定一个 JS Promise 可以跨进程终止继续执行。结合作者随后选定的首批插件，优先用 S3 签名 PUT、S.EE multipart 和七牛上传凭证流程验证 SDK；服务协议以官方文档和实际接入验收为准。

权限建议限定为当前上传文件、当前上传目标获准使用的凭据、插件自身存储与获准请求的服务。优先提供凭据引用、认证注入和签名接口，避免默认把整个凭据库暴露成 JS 对象；如果协议确实需要原始秘密，也只能在明确授权范围内获得，不能声称脚本天然无法外传它能读到的内容。网络重定向与域名变化同样受约束。

## 原生运行时与后台限制

Apple JavaScriptCore 支持在 Swift 或 Objective-C App 中执行 JS，并通过 JSExport 暴露宿主方法。Promise 可以桥接异步操作，但 fetch、Node 文件模块、crypto 等不是裸 JSContext 的完整内建环境，需由 SDK 提供。[JavaScriptCore](https://developer.apple.com/documentation/javascriptcore)、[JSExport](https://developer.apple.com/documentation/javascriptcore/jsexport)、[JSValue](https://developer.apple.com/documentation/javascriptcore/jsvalue)

JavaScriptCore 可以作为候选，但本轮没有证明其公开 API 能提供每插件硬内存预算或可靠死循环中止。WebKit 中 `JSContextGroupSetExecutionTimeLimit` 出现在私有头文件，不能直接当作 App Store 可依赖的公开 SDK。独立 JSContext 也不等于独立进程沙箱。运行时验证必须覆盖死循环、内存膨胀和宿主请求卡住，再决定最终引擎。[WebKit 私有头文件](https://github.com/WebKit/WebKit/blob/main/Source/JavaScriptCore/API/JSContextRefPrivate.h)

iOS 后台 URLSession 可由系统继续传输，JS 则不会因此保证常驻。后台上传应使用文件体，排队可能使短期签名过期，需要持久化恢复与服务级别重签策略。Apple 提供特定延迟请求的替换回调，但不能把它理解成所有后台等待都能无条件刷新签名。[后台传输](https://developer.apple.com/documentation/foundation/downloading-files-in-the-background)、[延迟请求回调](https://developer.apple.com/documentation/foundation/urlsessiontaskdelegate/urlsession(_:task:willbegindelayedrequest:completionhandler:))

最低系统已确定为 iOS 26 / macOS 26；本轮没有在 26 系统上执行运行时或后台上传实测。

## 发行证据与未决选择

Magpie 官网列出 macOS、Windows 和 Linux，并提供直接下载及 Mac 签名、公证说明。本轮没有找到该插件机制作为 iOS App Store 产品的发行证据，不能用它的存在证明 uPic 的审核路径。[Magpie 官网](https://usemagpie.ai)

Apple 2.5.2 限制下载执行改变功能的代码，4.7 对部分插件等软件提供有条件的路径，其中 4.7.2 对原生能力暴露有要求。可行性应以 uPic 的具体 SDK 与发行方式验证，既不预设脚本必然被拒，也不保证通过。[App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)

共同 SDK 的受控能力范围和目录外安装均已接受。运行时选型、模块桥接和恢复机制由后续技术验证解决，不要求作者代为选框架。根据后续 Bob 参考，对网络执行、密码学基础能力与图床协议的具体划分见 [Bob 与职责划分](bob-and-plugin-responsibilities.md)。
