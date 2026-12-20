# 图标册（IconHunter）

把 iCloud 快捷指令「AppStore图标」的功能写成原生 iOS App：搜索任意 App，拿到它的高清图标原图。UI 用与 XMGO 同款的液态玻璃（glassEffect 卡片、玻璃按钮、底栏滚动收起、主题色全 App 跟随）。

## 功能

- 按 App 名称搜索（Apple iTunes Search API，无需密钥）
- 粘贴 App Store 链接、数字 App ID、Bundle ID 直接解析
- 开发者全部 App：详情页一键列出该开发者的全部 App
- 历史图标：双源存档（Legacy Store 按版本绑定的图标 + Wayback Machine 商店页快照提取，含各地区带 slug 的商店页形式，只查近 12 个月、逐版本取图并按快照内嵌的版本历史标注每个版本），时间线网格展示，可存相册/分享/复制链接，结果本地缓存
- 收录信息导出：一键复制名称/Bundle ID/图标链接等信息（文本版与 JSON 版）
- 商店地区可选（默认中国大陆），平台可选 iPhone / iPad / Mac
- 图标尺寸 512 / 1024，默认输出无蒙版方图（与快捷指令版一致），可切换圆角预览
- 保存到相册、分享到签名工具、复制图片链接、复制 Bundle ID
- 历史记录（本地存储）
- 详情页带版本、更新日期、评分、大小、最低系统等信息
- 主题色 6 色可选，全 App 跟随
- App 图标含暗黑模式变体（深底白线版）

## 技术路线

- SwiftUI 原生，iOS 26 液态玻璃，Bundle ID `com.karliang.iconhunter`
- XcodeGen 生成工程，GitHub Actions 打未签名 IPA，LcSign 自签安装
- 图标来源：iTunes Search API 返回的 `artworkUrl512`，尺寸段改写为 `1024x1024bb` 取 1024 原图，失败回退 512
