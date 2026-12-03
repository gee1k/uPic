# 可选远端删除能力（`object.delete`）

可选运行时能力 `object.delete` 允许支持远端删除的插件在用户主动确认删除历史记录时，同步构造并校验一次远端删除请求。该能力不授予额外的网络白名单、本地文件访问或自动信任；宿主仍按 manifest 的 `allowedHosts` 与 `endpointFields` 严格校验删除目标 URL。

## 声明门槛

需要支持远端删除的插件必须使用协议 `2` 并在 `requiredCapabilities` 中声明 `"object.delete"`：

```json
{
  "sdkVersion": 2,
  "requiredCapabilities": ["object.delete"]
}
```

- 声明 `"object.delete"` 时，入口 `plugin.mjs` 必须导出两个本地声明的同步非 generator 函数：`prepareDelete` 和 `finishDelete`；构建器会将二者绑定到 `globalThis.prepareDelete` / `globalThis.finishDelete`。
- 未声明 `"object.delete"` 时，不能导出 `prepareDelete` 或 `finishDelete`，构建产物保持仅暴露 `prepareUpload` 和 `finishUpload`。
- 不支持远端删除的服务（如 S.EE、Imgur 匿名上传、通用自定义 HTTP）省略 `"object.delete"` 即可。

## Hook 契约

### `prepareDelete(ctx)`

输入 `UPicDeleteContext`：

```ts
{
  config: Record<string, string | undefined>;
  secrets: Record<string, string | undefined>;
  record: {
    remoteKey?: string;
    remoteID?: string;
    url: string;
    filename: string;
  };
  timestamp?: string;
  nowSeconds?: number;
}
```

返回 `UPicPreparedDelete`：

```ts
{
  method: 'DELETE' | 'POST';
  url: string;
  headers: Record<string, string>;
  body?: string;
}
```

- `DELETE` 用于对象存储（S3 / OSS / COS）、GitHub Contents API、Lsky Pro v2、WebDAV 等标准 REST 删除端点；`POST` 用于七牛 Kodo RS（`/delete/<EncodedEntryURI>`）等 RPC 风格删除端点。
- `body` 可选，为 UTF-8 文本或 JSON 字符串（例如 GitHub Contents API `DELETE` 要求的 `{ message, sha, branch }`）。
- 需要签名时间戳的服务应优先使用宿主传入的 `ctx.nowSeconds`（以保证确定性测试），未提供时再回退当前秒级时间戳。
- 若配置缺失或记录缺少必要的删除标识（如 `remoteKey` / `remoteID`），应抛出固定且不含凭据或原始正文的 `Error`。

### `finishDelete(ctx)`

输入 `UPicFinishDeleteContext`：

```ts
{
  config: Record<string, string | undefined>;
  secrets: Record<string, string | undefined>;
  record: {
    remoteKey?: string;
    remoteID?: string;
    url: string;
    filename: string;
  };
  prepared?: UPicPreparedDelete;
  response: {
    status: number;
    headers: Record<string, string>;
    bodyText: string;
    body?: string;
  };
}
```

返回 `UPicDeleteResult`：

```ts
{
  deleted: true;
}
```

- 确认服务返回成功状态（例如 `200` / `202` / `204`）及对应协议成功标记后返回 `{ deleted: true }`。
- 失败时必须抛出固定的 `Error`，不得返回 `{ deleted: false }`，也不得将服务端原始响应体或凭据回显到错误消息中。
- SDK 通用工具 `field`、`secret`、`optionalSecret`、`expectStatus`、`responseBody`、`deleteJSONResponse` 和 `responseHeader` 均兼容删除上下文与响应结构。
