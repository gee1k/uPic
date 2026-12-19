# 插件多语言文案（`metadata.localization`）

插件可在包内附带静态语言目录（`locales/*.json`）覆盖名称、简介、字段标签、提示文案与选项标签。翻译文件仅影响 UI 展示，不进入 QuickJS，也不改变字段 ID、选项值或网络权限。

## Manifest 声明

```json
{
  "minHostVersion": "2.1.3",
  "requiredCapabilities": ["metadata.localization"],
  "defaultLocale": "en",
  "localizations": {
    "en": "locales/en.json",
    "zh-Hans": "locales/zh-Hans.json"
  }
}
```

- `defaultLocale` 标明 `manifest.json` 内联文案的语言；最多声明 16 种语言，标签遵循 BCP 47 规范（如 `en`、`en-US`、`zh-Hans`、`zh-Hant`，不可用 `_` 或重复大小写）。
- 路径固定为 `locales/<文件名>.json`（仅允许 ASCII 字母/数字起始，可含 `.`、`_`、`-`，最长 240 字节，禁止嵌套目录或符号链接）。

## 语言文件格式

每个语言文件为平铺的 UTF-8 JSON 对象（最大 256 KiB），所有键必须对应当前 manifest 中已存在的显示槽位：

```json
{
  "plugin.name": "Example Upload Service",
  "plugin.description": "Upload files to your own service.",
  "fields.endpoint.label": "Upload Endpoint",
  "fields.endpoint.placeholder": "https://upload.example.invalid/upload",
  "fields.endpoint.help": "Full HTTP or HTTPS URL of your upload API.",
  "fields.region.options.auto.label": "Automatic"
}
```

| 键 | 最大长度（Unicode scalar） | 允许空串 |
| --- | ---: | --- |
| `plugin.name` | 100 | 否 |
| `plugin.description` | 4000 | 是 |
| `fields.<id>.label` | 100 | 否 |
| `fields.<id>.help` | 4000 | 是 |
| `fields.<id>.placeholder` | 1000 | 是 |
| `fields.<id>.options.<value>.label` | 100 | 否 |

- 选项键中的 `<value>` 必须使用 manifest 中原始 `option.value`，切勿翻译。
- 支持部分翻译：缺失的键自动回退至 `defaultLocale` 目录，再回退至 `manifest.json` 内联文案。
- 所有文案均按字面显示（`%`、`%@`、`{name}` 不会被插值）。

## 语言匹配与打包

- 宿主按应用当前语言逐键查找：先匹配完整标签再逐段缩短（如 `en-GB` → `en`）；中文按地区分别优先 `zh-Hans`（CN/SG）或 `zh-Hant`（TW/HK/MO）→ `zh`，不会跨简繁猜测。
- `upic-plugin-build`、`upic-plugin-package` 与 `upic-plugin-update` 会校验所有声明的语言文件，且仅打包声明过的文件。修改翻译内容同样需要递增 `manifest.version`。
- 模板 `template/` 已默认开启 `metadata.localization` 并附带 `locales/en.json` 与 `locales/zh-Hans.json`。
