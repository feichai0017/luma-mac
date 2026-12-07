# Mac App Store 产品页素材

[简体中文产品页](zh-Hans.md)和[美式英语产品页](en-US.md)包括显示名称、副标题、推广文本、描述和关键词。显示名称的可用性以 App Store Connect 创建记录时的结果为准。产品说明对应 Store 沙盒 target。支持页面与隐私政策见[商店说明](../README.md)。

| 图片 | 内容 |
| --- | --- |
| [文件空间](folder-1440x900.png) | 合成创作工作区的分类计数和大文件列表 |
| [账户与配额](accounts-1440x900.png) | 三份合成账户档案、余额和记录时间 |

两张 PNG 均为 1440 × 900、RGB。中英文产品页使用同一组真实中文界面。截图使用独立沙盒预览、正式商店 target 的 TabView 和原生 SwiftUI 页面。所有文件名、路径和账户数值都来自内存中的演示数据。

在具备图形会话和 Xcode 的 Mac 上，从仓库根目录运行 `python3 Store/Presentation/render.py` 可重新生成这两张图片。渲染器使用独立临时应用、不同的 Bundle ID 及商店版的沙盒权限，并只绘制自己的窗口内容。脚本还会实际按下重复文件统计卡，确认对应的复核内容出现。产品归档不包含预览入口。

[Apple 截图规格](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/) · [Apple 产品页字段说明](https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information/)
