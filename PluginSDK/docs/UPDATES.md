# 签名更新发布

宿主的自动更新只接受本机已授权发布者的 Ed25519 签名。`dist/catalog.json` 是本地打包清单，不是更新端点。这个工具不会创建发行私钥、上传文件或发布更新；官方插件仍未设置线上更新 URL、公钥。

## 格式与信任

manifest 增加以下两个可选字段：

- `updateURL`：发布者实际控制的 HTTPS 更新元数据地址。
- `updatePublicKey`：Ed25519 **原始 32 字节公钥**的标准带填充 Base64，不是 PEM、SPKI DER 或 Base64URL。提供公钥必须同时提供更新地址。

版本采用严格 `major.minor.patch`，每段最多 9 位，没有前导零；当前不支持 prerelease 或 build suffix。`sdkVersion` 是插件协议版本 `1` 或 `2`，与插件版本、SDK 工具库版本分别管理；非空 `requiredCapabilities` 必须使用 `2`，见[兼容性合同](COMPATIBILITY.md)。

`updateURL` 的响应格式是 `UPicSignedPluginUpdate`：

```ts
{
  payload: string;   // Base64(UTF-8 JSON 的 UPicPluginUpdateOffer 原始字节)
  signature: string; // Base64(Ed25519 对上述解码 payload 字节的签名)
}
```

解码 payload 后的对象含 `id`、`version`、`packageURL` 和 `sha256`。SHA-256 覆盖用户实际下载的完整 ZIP 字节；签名覆盖 payload **原字节**，不覆盖外层 JSON，也不在验签前重排、格式化或重新编码 payload。

首次本机信任会绑定发布者的更新地址与公钥。HTTPS 包地址也必须无 URL 凭据和 fragment；元数据与插件下载拒绝重定向。包摘要、包内身份、版本和 SDK 都要再次校验。第三方发布者名称是自述信息，不是代码签名身份。

更新地址和包地址的原始字符串最多 8192 UTF-8 字节，显式端口必须为 1–65535。发布工具与原生宿主共享边界向量；Unicode 按 UTF-8 字节计数，不能用 JavaScript 字符串长度代替。签名 query 保持原样，不做重排或重新编码。

手动下载的更新保持待确认状态。自动安装要求本机开关开启、可信更新源仍有效，且版本严格更新。增加主机、endpoint 字段或运行时能力要求，改变配置字段、发布者、协议版本、更新地址或公钥都会要求再次确认。能力是兼容性条件，不会增加权限；当前宿主不支持的能力即使人工同意也不能安装。关闭自动更新在安装提交前还会复查。更换来源或公钥会撤销旧绑定并关闭自动更新；用户需要在权限界面明确授权新版本与新更新来源，之后自行开启自动更新。旧版本继续保留供已排队任务使用。

## 本地工具

使用 SDK 支持的 Node 22.13 及以上的 22.x，或 24 及以上。签名脚本本身只使用 Node 内建模块；构建/打包仍使用 SDK 的锁定依赖。发行私钥由发布者在仓库之外单独管理；工具读取已有 Ed25519 PKCS#8 PEM 文件，不生成私钥。CI 应使用受保护的临时文件，禁止把私钥、口令或私钥内容作为参数、日志、插件资源提交。当前 CLI 不直接接入硬件密钥或加密 PEM 口令交互。

先获取**公钥**并写入待发布插件的 manifest；确认 `updateURL` 已是你的真实发布地址，然后重新构建、打包。在安装了 `@upic/plugin-sdk` 的独立插件工程中，直接使用包提供的 `upic-plugin-sign` 与 `upic-plugin-package` CLI：

```sh
npx --no-install upic-plugin-sign public-key --private-key "$UPIC_SIGNING_KEY"
npx --no-install upic-plugin-package --plugin . --out ./dist
```

若在 `gee1k/uPic` 源码仓库根目录操作，也可直接运行 `node PluginSDK/scripts/sign-update.mjs ...` 与 `npm --prefix PluginSDK run package`（省略 `--plugin` 时默认打包官方集合）。

`public-key` 只输出 Base64 公钥。签名工具从 ZIP 根目录 manifest 派生插件 ID 与版本，核对签名私钥对应 manifest 公钥，并计算实际 ZIP 摘要。无需另外手抄身份或 SHA-256：

```sh
npx --no-install upic-plugin-sign sign \
  --private-key "$UPIC_SIGNING_KEY" \
  --package "$UPIC_PLUGIN_ARCHIVE" \
  --package-url "$UPIC_PACKAGE_URL" \
  --out "$UPIC_UPDATE_METADATA"
```

输出目标必须不存在，避免误覆盖包、旧工件或私钥。包 URL 应直达不可变版本工件，不能跳到另一主机或登录页。工具支持 STORE/DEFLATE ZIP，拒绝越界路径、重复路径、链接、异常展开大小、错误 CRC 和不支持的协议或运行时能力。宿主仍执行自己的完整包验证。

SDK 0.9.0 的打包 CLI 同样保护已存在的版本工件：相同 manifest / script 字节产生确定性 ZIP，可以重复打包；内容改变必须递增插件版本。`upic-plugin-package --overwrite` 仅供替换尚未发布的本地开发产物，不会授权宿主替换已安装的同版本，也不会传递给签名工具；签名工具继续拒绝覆盖已有元数据。

## 恢复本机损坏的安装包

当插件文件缺失或损坏，可重新导入原始版本包。宿主只恢复内容摘要与本机登记值完全一致的原包，以完整临时目录原子替换损坏目录；同版本不同内容仍拒绝，不通过删除旧目录再复制的方式修复。文件系统不支持原子操作或写入失败时，修复失败，既有目录和登记记录保持不变。

精确原包修复不修改信任、权限、更新源授权、停用状态、自动更新开关或固定版本；已撤销的信任不会因修复恢复。修复后的固定旧任务仍需经过完整执行授权。安装一个新的修复版本是另一条路径：新版本无法验证旧 manifest 时，不继承旧版本的更新源授权，也不自动改变旧任务固定的版本。

发布前用独立给定的可信公钥验签，并同时核对包摘要和身份：

```sh
npx --no-install upic-plugin-sign verify \
  --metadata "$UPIC_UPDATE_METADATA" \
  --public-key "$UPIC_UPDATE_PUBLIC_KEY" \
  --package "$UPIC_PLUGIN_ARCHIVE"
```

确认结果后再由发布者部署版本包和元数据；这些命令不会部署。第三方插件作者可将已签名或待索引的扩展提交至社区插件注册表与扩展仓库 [gee1k/uPic-Plugins](https://github.com/gee1k/uPic-Plugins)。没有签名公钥的旧插件可用明文 `UPicPluginUpdateOffer` 作为 `updateURL` 响应，但只能手动下载安装并在本机审核，不支持自动激活。

## 验证边界

`npm --prefix PluginSDK run check` 运行签名 CLI、独立 Node `crypto.verify`、内容篡改、错钥、错包、非法 URL/路径及输出覆盖测试。测试私钥只在进程内或系统临时目录生成，结束后删除，不是发行密钥。

`tests/fixtures/signed-update.json` 只含测试公钥、签名和公共元数据；其私钥没有保存。Swift 的 `nodePublisherEnvelopeVerifiesWithHostCryptoKit` 使用实际 `PluginCatalog.verifySignedOffer` 验证该 Node 工件及篡改拒绝，覆盖两端编码契约。离线通过不代表线上 HTTPS 部署、真实发布身份和真机更新流程已经验收。
