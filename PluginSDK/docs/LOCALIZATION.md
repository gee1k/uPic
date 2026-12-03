# 插件自己的显示文案（SDK 0.14.0）

插件可以在安装包中携带语言目录；宿主不会靠内置服务名称或字段 ID 去猜第三方插件的翻译。内联 manifest 保持默认显示文案，语言目录是可选的部分覆盖，不改变配置值、权限、ID、签名协议或上传行为。语言目录不进入 QuickJS，不需要在上传 hook 中处理语言。

## 声明与目录

在已有 manifest 增加以下字段，保留其他实际所需能力：

```json
{
  "sdkVersion": 2,
  "requiredCapabilities": ["metadata.localization"],
  "defaultLocale": "zh-Hans",
  "localizations": {
    "en": "locales/en.json",
    "zh-Hans": "locales/zh-Hans.json"
  }
}
```

`defaultLocale` 表示内联 manifest 的语言，不要求语言目录中一定有同语言文件。缺失、null 或空 `localizations` 保持原有内联行为；非空目录必须声明有效 `defaultLocale`、协议 2 与 `metadata.localization`。能力门槛让不支持插件语言目录的旧宿主拒绝安装，而不是忽略声明。构建工具核验作者的明确声明，不自动添加能力或修改插件版本。

语言代码是最多 63 个 ASCII 字符的语言/子标签：主语言 2–3 个字母，后续每段 2–8 个字母或数字，以 `-` 分隔。例如 `en`、`en-US`、`zh-Hans`；不接受 `_`、空白或单字符扩展段。最多 16 个语言，语言代码和文件路径都不能有仅大小写不同的重复。

目录只允许 `locales/<文件名>.json`，文件名必须从 ASCII 字母/数字开始，其后可用字母、数字、`.`、`_`、`-`；全路径最多 240 个 UTF-8 字节。不能嵌套目录、使用绝对路径、隐藏文件、百分号编码、反斜线、控制字符或向上路径。声明的文件及 `locales` 目录不能是符号链接。

## 部分语言文件

`locales/en.json` 是平铺的 UTF-8 JSON 对象，最大 256 KiB：

```json
{
  "plugin.name": "Custom upload service",
  "plugin.description": "Upload files to your own service.",
  "fields.endpoint.label": "Upload endpoint",
  "fields.endpoint.help": "Use the full HTTPS upload URL.",
  "fields.endpoint.placeholder": "https://upload.example.invalid/upload",
  "fields.region.options.auto.label": "Automatic"
}
```

上例的 `region` 字段和 `auto` 选项必须实际存在于 manifest。允许的键只对应当前 manifest 的显示位置：

| 键 | 上限（Unicode scalar 数） | 空字符串 |
| --- | ---: | --- |
| `plugin.name` | 100 | 不允许空白或空文本 |
| `plugin.description` | 4000 | 允许 |
| `fields.<id>.label` | 100 | 不允许空白或空文本 |
| `fields.<id>.help` | 4000 | 允许 |
| `fields.<id>.placeholder` | 1000 | 允许 |
| `fields.<id>.options.<value>.label` | 100 | 不允许空白或空文本 |

每个现有字段都可以提供 help/placeholder 翻译，即使内联未设置这两个可选文案。选项键使用 manifest 中**原始 option.value**，不要翻译 value。所有值必须是合法 Unicode 字符串；数组、嵌套对象、数字、布尔值和未知键都会失败。空 help/description/placeholder 是有意覆盖，不等同于缺失。空对象合法；缺失的显示键由宿主保留内联文案。

文案完全按字面显示：`100%`、`%@`、`{name}` 不会被格式化、插值或执行。不要写 `%@` 占位模板来动态拼装文案。这里只描述静态服务与表单元数据，不提供 hook 错误、服务响应或秘密值的动态翻译接口。

## 宿主选择与回退

界面使用当前应用语言，不根据上传目标的用户名称推断语言。每个显示键独立回退：先查应用语言候选，再查 `defaultLocale` 候选，最后保留内联 manifest 值。完整标签逐段缩短，例如 `en-GB` 查 `en-GB` 后查 `en`。中文会按地区确定脚本：CN/SG 优先 Hans，TW/HK/MO 优先 Hant；顺序为完整标签、对应 `zh-Hans` / `zh-Hant`、通用 `zh`，不会在未命中时猜另一种中文脚本。只有插件显式设置的默认语言可以作为最终默认脚本来源。

原生解析 API 可接受多项有序语言偏好用于测试或调用方；每个键按各项候选依次查找，再使用默认语言与内联回退。安装/更新读取时验证并保存语言文件快照，界面显示不再读取源插件目录或执行插件脚本。

## 构建、包与更新

```sh
npx upic-plugin-build --plugin .
npx upic-plugin-build --plugin . --check
npx upic-plugin-package --plugin . --out ./dist
```

构建（包括 `--check`）会读取并校验所有声明的目录文件。打包将 `manifest.json`、`plugin.js` 和声明的 JSON 文件按路径排序，使用固定时间戳和 ZIP STORE。只声明的语言文件会进入 ZIP；未声明的源目录文件不自动打包。打包验证器和更新元数据工具（`upic-plugin-update`）也校验目录，不会为缺少文件或含无效显示键的包生成更新元数据。

SHA-256 覆盖语言文件的实际 ZIP 字节。修改任何翻译时也必须增加插件版本；既有 ID/版本的不同 ZIP 默认不能被替换。SDK 版本、插件版本、manifest 的协议版本仍分别管理。旧版本的脚本输出 profile 和已经归档的包保持原字节。

模板已附带 `template/locales/en.json` 与 `zh-Hans.json`，但基础 manifest 仍使用协议 1，未声明目录。复制模板后按上面的声明显式启用；继续维护你的默认内联文案，并仅为需要的语言和显示键提供翻译。
