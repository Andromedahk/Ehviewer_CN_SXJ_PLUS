# EhViewer iOS

EhViewer iOS 是对本仓库 Android 版本的原生重写，目标是在遵守 iOS 平台限制的前提下，尽量保持浏览、搜索、阅读、下载和本地/NAS 管理体验一致。它不是 Android 工程的直接编译版本，网络、数据库、后台任务、阅读器和存储层均使用 Swift 重新实现。

> 当前为内部预览版，核心流程已经可用，但仍需要更多机型、弱网、后台和真实 NAS 环境的持续验证。请勿把它当作已经完成公开发行审核的稳定版本。

## 当前状态

| 项目 | 当前配置 |
|---|---|
| 版本 | 0.1.0（Build 1） |
| 开发分支 | iOS |
| 最低系统 | iOS / iPadOS 17.0 |
| 支持设备 | iPhone、iPad Universal App |
| 语言与并发 | Swift 6、严格并发检查 |
| 界面 | SwiftUI；阅读器使用 UIKit 的 UICollectionView / UIScrollView |
| 图片处理 | ImageIO 解码与按视口降采样 |
| 当前分发 | Xcode Development 或登记设备的 Ad Hoc 内部测试 |

功能迁移与验收的详细状态以 [Android → iOS 功能对照表](Docs/功能对照表.md) 为准，版本变化记录见 [CHANGELOG](CHANGELOG.md)。

## 已实现的主要功能

### 浏览、搜索与详情

- 首页、订阅、热门、七类排行榜，以及列表/网格显示。
- 游标与页码分页、日期跳转、分类过滤、刷新、失败重试和分页状态恢复。
- 普通、高级、多标签和图片搜索，支持搜索建议、历史与最后一次搜索恢复。
- 图库详情、翻译标签、预览图、评分、阅读进度、下载状态和强制刷新。
- 远程收藏、评论发布/编辑/投票、My Tags、Torrent 和站点归档下载。
- Cookie 登录、受限域名网页登录、E-Hentai/ExHentai 会话验证及 WebKit/URLSession Cookie 同步。

### 阅读器

- 在线、下载目录、本地图片目录、ZIP/CBZ、RAR/CBR、7z 和 SMB 内容统一进入同一阅读器。
- 分页和连续滚动，支持从左到右、从右到左和从上到下；连续模式页面之间显示黑色分隔。
- 捏合缩放、双击缩放、快速跳页、旋转保持和五种图片起始位置。
- 页面 Token、缓存命中、下载、失败重试、取消、预读和阅读进度恢复。
- 全屏、亮度、保持亮屏、时钟、电量、页码及后台预览保护。

### 下载与本地内容

- Background URLSession 下载队列、并发控制、暂停/继续、断点续传、失败重试和状态持久化。
- 原图/普通图选择，以及阅读时同步保存、缓存转正式文件和重启恢复。
- 下载目录采用 `<gid>-<清理后的画廊标题>` 命名，图片直接放在画廊目录中；旧的 `<gid>/originals` 布局会在维护过程中兼容迁移。
- 下载时保存标签、离线标签索引、下载内容按标签搜索和旧下载批量补齐标签。
- 遗失下载恢复、冗余清理、无效下载检查、目录绑定修复和逐画廊 ZIP 归档。
- 从 Files 导入外部文件，支持自然排序和损坏、加密或超限归档的可读错误。

### SMB、NAS 与迁移

- SMB2/3 配置档、Keychain 凭据、连接池、目录操作、远程读取缓存、暂存上传和原子提交。
- 本地与 NAS 双向逐画廊迁移，支持进度持久化、取消、异常跳过、重启恢复和幂等重跑。
- NAS 完整性检查与修复，核对目录名、画廊数量、原图数量和 manifest。
- NAS 异步删除队列：先移动到 DEL，离线或重启后继续。
- 与 Android 兼容的 Wi-Fi 二进制迁移协议，并增加版本握手、校验和与断点保护。

### 系统集成与安全

- Share Extension 接收网页、文本和图片；App Group 用于扩展与主 App 的临时交接。
- ehviewer:// 深链、网页链接解析、Files 文档打开和用户主动触发的剪贴板读取。
- Face ID/Touch ID 隐私锁、应用切后台遮罩、录屏/镜像保护、深色和纯黑主题。
- Cookie、令牌与 SMB 密码存入 Keychain；日志和诊断导出会过滤敏感字段。

## 当前限制

- 项目尚未提供面向公众的正式 IPA、App Store 或 TestFlight 外部测试版本。
- Cloudflare 验证能否通过会受网络出口、账号状态和站点页面变化影响。
- Universal Links 需要目标网站部署匹配的 AASA 文件；未满足时仍可使用 ehviewer:// 或应用内链接解析。
- 用户从系统多任务界面强制退出 App 后，iOS 不保证后台下载或维护任务继续，重新打开 App 后会按持久状态恢复。
- 自动翻页、单页导出等增强项仍按功能对照表继续完善。
- SMB/NAS、后台挂起、磁盘不足、超大画廊和 iPad 交互仍应按 [可靠性与性能专项测试](Docs/可靠性与性能专项测试.md) 在真实设备上验收。

## 构建与安装

### 环境要求

- 一台可以运行 Xcode 的 Mac。
- Xcode 16 或更新版本。
- iOS/iPadOS 17.0 或更新版本的设备，或 Xcode 提供的模拟器。
- 真机安装需要 Apple ID；向登记设备分发 Ad Hoc 包需要有效的 Apple Developer 账号、证书和 Provisioning Profile。

### 使用 Xcode

~~~sh
git clone -b iOS https://github.com/Andromedahk/Ehviewer_CN_SXJ_PLUS.git
cd Ehviewer_CN_SXJ_PLUS
open iOS/EhViewer.xcodeproj
~~~

打开工程后：

1. 选择 EhViewer Target，在 Signing & Capabilities 中选择自己的 Team。
2. 为主 App 和 Share Extension 配置自己拥有的唯一 Bundle ID。
3. 如需 Share Extension、App Group 和 Universal Links，主 App、扩展、App Group 与描述文件中的标识必须完全一致。
4. 连接并解锁 iPhone，启用开发者模式，在 Xcode 顶部选择设备后点击 Run。
5. 首次安装后如果系统要求信任开发者，请在设备的“设置 → 通用 → VPN 与设备管理”中完成信任。

个人签名能力不足时，App Group、Associated Domains 或 Share Extension 可能无法签名；可以先用模拟器验证，或使用支持对应 Capability 的开发者账号。不要把证书、私钥、Provisioning Profile、设备 UDID、Cookie 或个人 Team ID 提交到仓库。完整的内部签名流程见 [构建与发布检查表](Docs/发布检查表.md)。

向朋友分发时，应使用已登记对方设备 UDID 的 Development/Ad Hoc 描述文件重新签名；安装包不能脱离其签名与设备授权范围使用。

## 本地验证

运行 Swift Package 测试：

~~~sh
swift test --package-path iOS/Packages/EhViewerKit
~~~

执行无需签名的模拟器构建：

~~~sh
xcodebuild \
  -project iOS/EhViewer.xcodeproj \
  -scheme EhViewer \
  -configuration Debug \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO \
  build
~~~

发布元数据检查：

~~~sh
bash iOS/Scripts/validate-release.sh
~~~

GitHub Actions 会对 iOS 和 main 分支中的 iOS 变更运行 Package 测试、Xcode 测试和 Internal 模拟器构建。签名的内部 IPA 只在手动触发或 ios-v* 标签流程中生成，签名材料通过 GitHub Secrets 临时注入，仓库不保存证书或描述文件。

## 工程结构

~~~text
iOS/
├── EhViewer.xcodeproj/             # Xcode 工程
├── AppShell/                       # App 生命周期、组合根、深链、后台任务、Share Extension
├── AppShellTests/                  # App Target 测试
├── Configurations/                 # Debug / Release / Internal / Version 配置
├── Docs/                           # 功能、架构、协议、测试与发布文档
├── Scripts/                        # 版本和发布检查脚本
└── Packages/EhViewerKit/
    ├── Sources/
    │   ├── Domain/                 # 领域模型与协议
    │   ├── Database/               # SQLite 数据层
    │   ├── EHNetworking/           # 网络、登录、解析与服务器交互
    │   ├── ReaderCore/             # 阅读状态机
    │   ├── DownloadCore/           # 下载队列与恢复
    │   ├── Storage/                # 本地、归档、Files、SMB/NAS
    │   └── Features/               # SwiftUI 页面与 UIKit 阅读器
    └── Tests/                      # 各模块自动测试
~~~

模块依赖、并发边界、数据存储和平台差异详见 [iOS 平台与架构决策](Docs/平台与架构决策.md)。

## 相关文档

- [Android → iOS 功能对照表](Docs/功能对照表.md)
- [iOS 平台与架构决策](Docs/平台与架构决策.md)
- [SQLite 数据层](Docs/SQLite数据层.md)
- [SMB 技术验证与接入](Docs/SMB技术验证与接入.md)
- [Wi-Fi 数据迁移协议](Docs/Wi-Fi数据迁移协议.md)
- [可靠性与性能专项测试](Docs/可靠性与性能专项测试.md)
- [构建与发布检查表](Docs/发布检查表.md)
- [Universal Link 部署说明](Docs/UniversalLink部署.md)

## 免责声明

本项目仅用于学习、兼容性研究和个人使用。使用者应自行确认目标网站条款、内容访问资格、版权、隐私及所在地区法律要求。iOS 全功能版本目前只按源码自签名或封闭登记设备测试交付。
