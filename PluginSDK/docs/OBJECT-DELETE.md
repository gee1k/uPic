# 远端对象删除（`object.delete`）

`object.delete` 允许插件在用户确认删除历史记录时，同步构造并校验一次远端删除请求。目标 URL 仍受 manifest 的 `allowedHosts` 与 `endpointFields` 约束。

## Manifest 声明

```json
{
  "minHostVersion": "2.1.3",
  "requiredCapabilities": ["object.delete"]
}
```

- 声明 `"object.delete"` 时，`plugin.mjs` 必须导出同步函数 `prepareDelete(ctx)` 与 `finishDelete(ctx)`。
- 未声明时不得导出这两个函数。

## Hook 契约

### `prepareDelete(ctx)`

```ts
// 输入 UPicDeleteContext
{
  config: Record<string, string | undefined>;
  secrets: Record<string, string | undefined>;
  record: { remoteKey?: string; remoteID?: string; url: string; filename: string };
  timestamp?: string;
  nowSeconds?: number;
}

// 返回 UPicPreparedDelete
{
  method: 'DELETE' | 'POST';
  url: string;
  headers: Record<string, string>;
  body?: string;
}
```

- `DELETE` 适用于 S3 / OSS / COS、GitHub Contents API、Lsky Pro v2、WebDAV 等 REST 接口；`POST` 适用于七牛 Kodo RS（`/delete/<EncodedEntryURI>`）等 RPC 接口。
- `body` 可选，为 UTF-8 文本或 JSON 字符串（如 GitHub `DELETE` 要求的 `{ message, sha, branch }`）。
- 需要签名时间戳时优先使用宿主传入的 `ctx.nowSeconds`。缺少必要字段或 `remoteKey` / `remoteID` 时抛出不含凭据的固定 `Error`。

### `finishDelete(ctx)`

```ts
// 输入 UPicFinishDeleteContext
{
  config: Record<string, string | undefined>;
  secrets: Record<string, string | undefined>;
  record: { remoteKey?: string; remoteID?: string; url: string; filename: string };
  prepared?: UPicPreparedDelete;
  response: { status: number; headers: Record<string, string>; bodyText: string; body?: string };
}

// 返回 UPicDeleteResult
{ deleted: true }
```

- 确认 HTTP 状态（如 `200` / `202` / `204`）与协议成功标记后返回 `{ deleted: true }`；失败时必须抛出不含服务端正文与凭据的 `Error`（不得返回 `{ deleted: false }`）。
- `field`、`secret`、`optionalSecret`、`expectStatus`、`responseBody`、`deleteJSONResponse` 与 `responseHeader` 均兼容删除上下文。
