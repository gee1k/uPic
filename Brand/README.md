# uPic 图标

继续使用旧版的蓝色云朵与白色曲线上传箭头，保留用户熟悉的轮廓。新版合并云朵的内部接缝，简化阴影，并使用略带冷色的白色底面。没有换成通用的上传托盘符号。

`AppIcon-Master.png` 是两端共同使用的不透明、正方形母版。使用 imagegen 根据用户提供的旧版图标生成，再人工检查轮廓、箭头和边缘；透明抠图候选因底边伪影没有采用。最终母版直接保存到仓库，不依赖个人临时目录或再次生成。

生成时的设计要求：

> Preserve the legacy uPic identity: four rounded blue cloud lobes and a broad white upward arrow with a curved base. Clean continuous cloud silhouette, restrained cyan-to-azure gradient, soft arrow shadow, generous breathing room, opaque cool off-white square background. No text, border, extra symbol or baked outer rounded corners.

运行 `swift Scripts/generate-icons.swift` 生成 asset catalog。脚本使用 Core Graphics/ImageIO，仅做尺寸、macOS 外围透明留白、圆角遮罩和轻阴影处理。iOS 的 1024 × 1024 图标保持不透明，由系统提供图标遮罩；macOS 输出 16、32、128、256、512 点的 1x/2x 图标。

App icon 是 asset catalog 中的 `AppIcon`，不是菜单里的 SF Symbol。系统设置或 Dock 可能保留旧安装的图标缓存；以新构建中的资源与该构建的关于页面为准。

## 系统入口

`MacUploadGlyph.swift` 是小尺寸单色矢量图标：饱满的云朵与留白上传箭头。空心细线在状态栏中视觉重量偏轻，改用实心轮廓，箭头肩部略带圆角，保持小尺寸辨识度。macOS 宿主和 Finder Sync 扩展编译同一份源文件，避免两个入口各用不同上传符号。状态栏使用 18 点模板图，菜单使用 16 点；上传时状态栏叠加进度环与百分比。

Finder 会跨进程复制扩展菜单图片，模板着色不能依赖宿主的 AppKit 行为。因此 Finder 每次生成菜单时按当前外观解析单色图形；宿主状态栏仍由系统着色。文件、剪贴板、截图、设置等动作使用各自的线条 SF Symbols，存储服务保留品牌标识。
