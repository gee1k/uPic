# 文件保存与命名能力

`manifest.json` 的 `fileSaveCapability` 声明目标服务支持的客户端命名粒度：

| 值 | 宿主行为 | 插件职责 |
| --- | --- | --- |
| 省略、`null` 或 `"serverAssigned"` | 由服务端决定名称，忽略目录与命名规则 | 返回服务端响应的最终 URL |
| `"filename"` | 仅渲染文件名，忽略目录；`ctx.objectKey === ctx.file.name` | 将 `ctx.file.name` 填入协议允许的文件名字段 |
| `"objectKey"` | 渲染完整目录与文件名；`ctx.objectKey` 含完整路径，`ctx.file.name` 为 basename | 在请求路径、签名与上传凭证中使用完整 `ctx.objectKey` |

使用 `"filename"` 或 `"objectKey"` 时，必须在 `manifest.json` 中同时声明 `"upload.naming"`：

```json
{
  "minHostVersion": "2.1.3",
  "requiredCapabilities": ["upload.naming"],
  "fileSaveCapability": "objectKey"
}
```

## 路径编码与任务稳定性

- 宿主在图片处理完成后解析一次保存规则，因此 `ctx.file.name` 的扩展名与最终上传格式一致。
- `ctx.objectKey` 为**未 URL 编码的原始 Unicode 路径**（例如 `照片/2026/封面 +%.png`）。对象存储可直接使用 `target(baseURL, ctx.objectKey)` 拼接并按路径段编码；请勿在插件内重复随机改名、二次拼接日期或整段 `encodeURIComponent`。
- 签名、请求路径与最终结果 URL 必须使用同一个 `ctx.objectKey`。
- `objectKey` 与 `file.name` 随入队任务固定，重试和 `finishUpload` 均复用相同值。

十个官方插件中，S3、OSS、COS、七牛、GitHub 与 WebDAV 声明 `fileSaveCapability: "objectKey"`，其余四个（S.EE、Imgur、Lsky Pro、自定义 HTTP）采用默认 `serverAssigned`。
