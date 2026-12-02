# uPic 收费与试用方式调查

当前决策更新（2026-10-07）：开发版没有已发行试用用户，首发采用 Apple 零价非消耗型商品的 7 天试用及永久 Pro。以下为历史调查，14 天已被新决策替代；商店具体配置见 [发行合同](../release/app-store-connect.md)。

调查日期：2026 年 10 月 2 日。作者随后接受 Q15 方案 A：两端免费下载、14 天完整且不自动续费的试用、永久 Pro 内购解锁。下文保留市场依据及其他方案作为比较，具体价格与跨平台权益未确定。本轮核对公开官方页面和旧 iOS 源码，未访问 App Store Connect、购买商品或修改上架价格。

## 市场中存在的选择

下表为当前官网美元标价或注明地区的 App Store 页面，不是结账报价；地区、税费及渠道可能不同。Dropshare 与 uPic 接近，其他为相邻的 Apple 工具产品。收费设计不能证明实际营收、转化率或大多数用户是否接受。

| 产品与渠道 | 当前可见模式 | 试用与边界 |
| --- | --- | --- |
| Dropshare Mac 官网直售 | $39 一次性，最多 3 台 Mac，含 6.x 更新 | 7 天完整试用；与 iOS 分开销售；有旧大版本升级优惠。[官网](https://dropshare.app/) |
| Dropshare iOS，美区 App Store | 免费下载；$2.99/月、$8.99/年、$17.99 永久 Pro 并存 | 官网宣传 7 天试用；不把订阅试用与永久 IAP 自动捆绑理解为同一交易。[商店](https://apps.apple.com/us/app/dropshare-file-sharing-tool/id932316817) |
| CleanShot X 官网直售 | Basic $35 永久使用，含一年更新；随后可选 $19/年续更新。Pro 当前按年付折算 $10/用户/月 | Basic 与带更多云服务的 Pro 要区分；官网不提供免费试用，有 30 天退款；Setapp 试用属于另一渠道。[价格](https://cleanshot.com/pricing)、[FAQ](https://cleanshot.com/faq) |
| Shottr 官网直售 | Basic $12、Friends Club $30，一次性购买 | 免费版 30 天后提醒购买，仍可长期使用多数功能；商业使用要求许可。[购买说明](https://shottr.cc/purchase.html) |
| Paste 官网 | 个人年付 $29.99，另有月付与 Lifetime 选项；本轮未确认后两档金额 | 7 天完整试用；官网试用不自动扣费，App Store 订阅试用会续费。同步使用用户 iCloud，说明订阅并不必然依赖开发者自建数据云。[价格](https://pasteapp.io/pricing)、[试用](https://pasteapp.io/download)、[隐私](https://pasteapp.io/privacy) |

直接替代品中，PicGo 提供开源下载及插件生态；uPic 的付费理由需要落在原生操作、双端协作与可靠性等具体体验上，不能只靠支持图床数量。[PicGo 官方仓库](https://github.com/Molunerfinn/PicGo)

## 对 uPic 的判断

订阅增加持续付费的机会，但总收入还取决于触达人数、付费转化、续费留存、退款与维护成本。更高的单个留存用户收入，不能推出总体收入一定更高。公开竞品定价没有提供 uPic 的转化率或续费率，本轮不捏造市场反感比例或收益预测。

当前 uPic 范围以用户自己的存储、iCloud、原生上传和插件为主。持续适配系统、服务协议与维护插件有实际价值，可以解释合理的持续收费；同时用户也可以选择免费上传工具。我的判断是：首版以完整试用后永久 Pro 解锁为主，较容易说明购买所得；年付与永久并行也有直接同类先例，适合在作者更重视持续收入时进一步验证。只提供订阅不是当前首选。这是产品建议，不是市场已经证明的最优答案。

买断也应明确权益范围：已购买的功能永久解锁，不自动承诺所有未来新产品和重大新增功能都免费。未来独立的新能力或大版本升级可以另行设计价格，但不撤回已购功能、不把必要的现有功能维护伪装成重新购买。CleanShot 的更新期模式可作参考，不能直接把官网分发规则照搬到 App Store。

## 已接受的首次体验

- 两端免费下载，配置及连接检查可先完成；用户主动开始 14 天完整试用。14 天已作为首版方案接受，不代表调研证明它是最佳长度。
- 试用覆盖真实上传、多个插件和 iCloud 跨设备体验，不用一两次上传或按图床类型切割体验。试用为不自动续费的体验，到期由用户主动购买。
- 到期后保留已有配置和历史，允许查看、复制已有链接和导出历史；购买限制作用于继续发起的新上传，不中断已开始的任务。
- 首版提供非消耗型的永久 Pro 内购，包含基础上传、同步与插件支持，不提供订阅档位。价格、跨端权益范围与试用计时一致性后续单独确定。

Apple 的非消耗型内购适合一次购买后持续解锁功能。非订阅 App 也可按 3.1.1 使用零价格、命名为“XX-day Trial”的非消耗型商品提供限时试用，并明确时长、到期限制和解锁价格。自动续期订阅需要持续价值；具体方案仍按实际提交验收。[内购类型](https://developer.apple.com/help/app-store-connect/reference/in-app-purchases-and-subscriptions/in-app-purchase-types)、[App Review 3.1.1 与 3.1.2](https://developer.apple.com/app-store/review/guidelines/#in-app-purchase)

## 旧用户权益与数据导入分别处理

旧 iOS 美区页面目前显示免费下载及 uPic Pro $3.99；用户说明旧 Mac 为付费下载。Mac 本轮公开商店页面未成功读取，未据此推断当前价格。[iOS 商店](https://apps.apple.com/us/app/upic-hosting-tool/id1510718678)

旧 iOS `master` HEAD `c9d7a8aa194796fbbca9fbd1d171797d754309dc` 的只读证据：

- `uPic/Controller/Purchase/PurchaseViewController.swift:227` 显示 Forever；商品为 `com.svend.uPic.ios.pro`，见 `uPic/Tool/Constant.swift:147`。源码采用单次购买与恢复逻辑，支持永久 Pro 的设计意图；实际商品类型仍以 App Store Connect 为准。
- `uPic/Extension/UPicCoreExtension.swift:18` 及 `:43` 将 SM.MS、微博列入免费范围，其他图床受 Pro 限制；`uPic/Controller/Preferences/PreferencesViewController.swift:153` 将手动 iCloud 配置操作放在 Pro 内。
- `uPic/Controller/Purchase/PurchaseViewController.swift:315` 实现恢复购买；`uPic/Tool/Tool.swift:201` 附近的本地购买标记仅为缓存，不能作为新版权益的唯一证明。本轮未输出源码中的敏感常量。

Mac 从付费下载改为免费加内购有 Apple 官方迁移方法：验证 `AppTransaction`，结合商业模式切换版本识别旧获取者，延续对应权益；iOS 则恢复原 Pro 商品的有效交易。原始获取版本／日期不是支付金额证明，促销免费、退款、沙盒及重装需要测试；不能用旧数据存在或本机布尔值代替商店证据。[Apple 商业模式变更教程](https://developer.apple.com/documentation/storekit/supporting-business-model-changes-by-using-the-app-transaction)

保留两个旧 App 商店记录时，不自动承诺跨平台购买互通。也不为统一收费体验而立即引入新的用户账号或授权服务器。旧数据导入仍按作者澄清推进：先完成新应用；低成本、边界清楚的导入尽量纳入首版，复杂适配单独后置，既不取消导入，也不让它左右新架构。
