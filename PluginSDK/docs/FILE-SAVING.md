# 文件保存能力

SDK 0.13.0 增加 manifest 的 `fileSaveCapability`。它描述服务协议能够尊重的命名规则，不是文件访问权限，也不保证公开 URL 的结构。

| 声明 | 宿主行为 | 插件责任 |
| --- | --- | --- |
| 缺失、`null` 或 `serverAssigned` | 服务决定名称，不应用用户的目录/改名规则 | 按实际响应返回最终 URL；不能承诺控制服务端文件名 |
| `filename` | 渲染文件名，忽略目录规则；`ctx.objectKey` 等于 `ctx.file.name` | 将 `ctx.file.name` 交给协议允许的文件名字段；multipart 文件名由宿主生成 |
| `objectKey` | 渲染目录和文件名；`ctx.objectKey` 包含完整路径，`ctx.file.name` 仅为 basename | 在对象路径、签名或上传 token 中使用完整 `ctx.objectKey` |

`filename` / `objectKey` 必须同时声明以下门槛；缺失即拒绝构建、打包和原生安装/执行：

```json
{
  "sdkVersion": 2,
  "requiredCapabilities": ["upload.naming"],
  "fileSaveCapability": "objectKey"
}
```

保留 manifest 的其他必填字段。协议 1 宿主会按协议版本拒绝；已支持协议 2 但没有 `upload.naming` 的宿主会按未知能力拒绝。明确 `serverAssigned` 与不声明等价，不要求新增能力。未知枚举值或错误 JSON 类型一律拒绝，不退回默认值。

## 请求中的名称

宿主在准备实际上传字节后解析一次规则，因此扩展名与图片处理结果一致。`ctx.file.name` 是渲染后的上传 basename，原始显示名称另存于宿主的任务和历史；插件不能从 basename 推导原始文件名或读取本地路径。

`ctx.objectKey` 是未 URL 编码的 Unicode 文本。例如 `照片 文件/2026/10/03/封面 +%2F%5C%25?#.png` 中的空格、百分号、问号和井号都是原始字符。对象存储可用 `target(baseURL, ctx.objectKey)` 生成路径，后半段会成为 `.../%E5%B0%81%E9%9D%A2%20%2B%252F%255C%2525%3F%23.png`；不能预先 `encodeURIComponent` 整个 key，也不能再生成随机名、拼日期或重新展开模板。基址 URL 的 encoded slash 拒绝规则不适用于未编码的对象键。签名、传输和结果 URL 必须引用同一个对象键。服务协议的规范化由插件负责，SDK 不统一服务商签名。

`filename` 模式的目录为空；若 API 有专门的文件名字段，使用 `ctx.file.name`。声明这项能力意味着服务确实接受客户端文件名，不能仅因 multipart 带有 `filename` 就推断服务保存时会采用它。S.EE 与 Imgur 当前不声明命名能力；其返回 URL 仍由服务决定。

## 固定任务与兼容性

名称与对象键随入队任务固定，重试、恢复和 `finishUpload` 使用相同值；刷新签名时间不会重新选择目录或改名。插件升级不重新解释旧任务保存的名称，也不修改旧包字节。原协议包没有新能力声明，继续兼容原有调用。

当前十个官方插件已统一升级至 **`1.0.0`**（全部使用协议 `2` 与 `metadata.localization`）：S3、OSS、COS、七牛、GitHub 与 WebDAV 六个插件声明 `fileSaveCapability: "objectKey"` 与 `upload.naming`；S.EE、Imgur、Lsky Pro 与自定义 HTTP 默认采用 `serverAssigned`。既有服务的签名算法和对 `ctx.objectKey` 的使用保持不变。能力语义变化进入已有升级审核流程，不增加网络白名单、文件字节访问或自动信任。
