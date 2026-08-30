# EhViewer iOS 重写

本目录用于把现有 Android App 按功能等价原则重写为原生 iOS App。

当前阶段交付物：

- [Android → iOS 功能对照表](Docs/功能对照表.md)：页面、菜单、设置项、系统入口和后台服务的迁移基线。
- [iOS 平台与架构决策](Docs/平台与架构决策.md)：最低系统、设备范围、分发/成人内容边界、后台与 Files 策略，以及模块、并发和错误规范。
- [SQLite 数据层](Docs/SQLite数据层.md)：Android v8 表映射、迁移、事务和并发边界。
- 应用外壳：启动恢复、网页登录/Cookie 登录路由、游客模式、iPhone/iPad 主导航、浅色/深色/纯黑主题、首页/订阅/热门/排行榜真实业务、图库列表/网格组件和统一错误占位页。
- 基础设置：主题、标题/列表、缩略图、语言、阅读、下载、代理、Hosts、DoH 和网络连接参数表单；设置通过 SettingsStore 持久化，网络配置由 EHNetworking 校验并可重建 URLSession。
- ReaderCore：按 SpiderQueen/SpiderDen 语义实现逐页状态机、预览 Token/show key 获取、缓存优先、流式下载、失败重试、取消防陈旧回调、方向预读和 `.ehviewer` 阅读进度恢复。
- 阅读器 UI：以 SwiftUI 路由承载 UIKit `UICollectionView`/`UIScrollView`，支持分页与连续模式、左右/上下方向、捏合与双击缩放、快速跳页和旋转保持；图片通过 ImageIO 解码及视口降采样，不移植 Android OpenGL 路径。
- `EhViewer.xcodeproj`：基于以上决策创建的 Xcode 工程；SQLite v8 数据层、基础 URLSession 会话层、高级网络策略、登录/Cookie 会话，以及列表、首页、详情、图片页、账户与交互解析器已实现，其余业务模块仍在迁移中。

已确定的基线：iOS/iPadOS 17.0，iPhone + iPad Universal App，Swift 6、SwiftUI、SQLite、URLSession、Background URLSession、Keychain、LocalAuthentication、BackgroundTasks、UniformTypeIdentifiers。

工程按 `AppShell`、`Domain`、`Database`、`EHNetworking`、`ReaderCore`、`DownloadCore`、`Storage`、`Features` 划分；依赖方向和跨模块规则以架构决策文档为准。全功能版默认以源码自签名和登记设备测试交付，不以 App Store、TestFlight 外部测试或欧盟替代分发绕过成人内容政策。

任何 iOS 功能的新增、删减或行为变化，都应先更新功能对照表及验收方式，再进入实现。

统一存储读取边界已落地：本地目录、缓存、下载目录、ZIP/CBZ 和 SMB 均通过 `GalleryStorageReader` 暴露一致的列举、属性、完整/分段读取能力；原图、缩略图和元数据为独立命名空间，可组合成“原图在 SMB、缩略图在缓存、元数据在本地”的逻辑图库。外部 SMB 目录支持经系统 Files/File Provider 短时授权和协调读取，原生 SMB 客户端则接入同一传输协议。

在线阅读页由 `ReaderSession` actor 统一持有状态：启动时恢复 Android 兼容的 `.ehviewer` 元数据，页面按“阅读缓存 → 下载目录/归档/SMB → 网络”查找；网络路径先取页面 Token，再以 HTML 获取 show key、后续优先走 `showpage` API，Key mismatch 会清空 key 并回退 HTML。SMB 命中会暂存到本地阅读缓存，当前页变化会原子保存进度并按阅读方向重排预读。

阅读器界面由 `ReaderView` 接入详情页的“开始/继续阅读”和预览图指定页入口。分页与连续模式共用 `UICollectionView`，单页 `UIScrollView` 负责捏合、双击和图片内平移；方向或屏幕尺寸变化会保留当前页，页面进度同时写回 `.ehviewer` 和 SQLite 书签。

## 工程骨架

本目录基于 `Docs/平台与架构决策.md` 创建 Swift/Xcode 工程；当前已完成 SQLite 数据层，以及请求头、Cookie、重定向、取消、超时、重试、缓存、错误映射、E/EX 路由、原生代理、Hosts/DoH 解析与站点切换组成的网络层。登录层支持手工 Cookie、受限域名 WKWebView、E/EX 站点验证、WKWebView/URLSession 双向 Cookie 同步、Keychain 恢复及完整退出。首页、订阅、热门和排行榜已接入真实网络仓库；列表支持下拉刷新、自动游标/页码分页、失败重试、去重、页码与日期跳转、十类组合筛选，以及可持久化的列表/网格模式。搜索已接通普通/订阅/上传者/标签范围、完整高级参数、多标签精确语法、历史与本地标签建议、图片 multipart 上传，并可在重启后恢复最后一次搜索结果和分页游标。详情页现已接通远程收藏、完整评论与编辑/投票、评分、My Tags、Torrent、H@H 和 Archiver 请求；Torrent 与站点归档以流式文件传输保存到 Files 可见的 `EhViewer Downloads`，并支持系统分享/导出。ReaderCore 已接通在线页 Token、缓存/下载目录/归档/SMB 命中、图片下载、取消重试、预读和进度恢复；UIKit 阅读器已接通分页/连续、三向布局、缩放、快速跳页和旋转。上述请求按 Android 字段执行契约测试，解析仍使用同步 fixture 回归；自动翻页、页面导出等其余阅读器增强项与长期后台下载协调继续按功能对照表迁移。

高级网络能力遵守 iOS 公开 API 边界：iOS 17 起 HTTP CONNECT 与 SOCKSv5 代理会直接配置到 URLSession；自定义 Hosts 和 DoH 可按“自定义 → 内置 E/EX → DoH → 系统 DNS”的顺序解析并用于健康检查。URLSession 不提供安全注入逐请求 DNS 结果或独立覆盖 HTTPS SNI/校验名的公开接口，因此后两者会明确报告为诊断能力，域名前置会明确回退普通 HTTPS，绝不通过伪造 `Host` 或关闭 TLS 校验制造“已启用”的假象。

## 工程结构

```text
iOS/
├── EhViewer.xcodeproj/             # AppShell App Target + AppShellTests
├── AppShell/                       # SwiftUI 入口、组合根、Info.plist、OSLog 实现
├── AppShellTests/                  # Xcode 单元测试 Target
├── Configurations/                 # Base / Debug / Release xcconfig
└── Packages/EhViewerKit/
    ├── Package.swift
    ├── Sources/                    # Domain、Database、EHNetworking、ReaderCore、DownloadCore、Storage、Features
    └── Tests/                      # 七个 Swift Package 测试 Target
```

## 当前基线

- iOS/iPadOS 17.0，iPhone + iPad Universal App
- Swift 6，Complete Strict Concurrency Checking
- AppShell 只能在组合根创建具体基础设施实现
- `Domain` 不依赖其他项目模块；基础设施模块只向下依赖 `Domain`
- `Features` 只依赖 `Domain`、`ReaderCore` 和 `DownloadCore`
- Debug / Release 配置已拆分到 `Configurations/`
- `UIFileSharingEnabled` 与 `LSSupportsOpeningDocumentsInPlace` 已按平台决策写入 Info.plist

## 应用外壳

- Features/Search/GallerySearchView.swift 提供关键词、普通/订阅/上传者/标签搜索范围、分类多选、最低评分、页数范围、历史/标签建议和快速搜索入口；多标签使用 Android 的精确命名空间语法，高级参数按 ListUrlBuilder 字段生成请求。
- Features/Search/ImageSearchView.swift 与 EHNetworking/GalleryImageSearchRequestBuilder.swift 支持相似度、仅封面、已删除图库选项，并按 Android 字段构造图片 multipart 上传；SearchSessionStore.swift 保存最后一次文字/图片搜索的列表快照和分页游标，恢复时不保存或重传原图。
- Features/Search/SavedSearchesView.swift、SavedSearchesEditor 与 Features/Tags/TagSelectorView.swift 支持快速搜索新增/执行/重名校验/删除/排序，以及分组标签选择、本地译名、选择 chips 和确认回填。
- Features/Favorites/FavoritesView.swift、Features/History/HistoryView.swift 与 Features/Bookmarks/BookmarksView.swift 提供本地收藏、浏览历史和阅读书签的离线列表、关键词搜索、手动新增/编辑、单条删除和清空；Features/Filters/FilterRulesView.swift 支持过滤规则搜索、CRUD、启停，Features/Comments/CommentBlacklistView.swift 支持评论用户黑名单搜索和 CRUD，页面均提供错误重试。
- 系统入口已统一接入：`AppShell/DeepLinkRouter.swift` 转发 Universal Link、网页 URL、分享文本/图片、剪贴板和 Files 文件；`Features/Shell/ExternalEntryRoute.swift` 负责安全解析与规范化，`Features/Shell/ClipboardLinkAction.swift` 只在用户点击时读取剪贴板。
- `AppShell/ShareExtension/ShareViewController.swift` 接收文本、网页 URL 和图片分享；文本进入关键词搜索，图片以相似扫描并显示已删除图库为默认选项，通过 App Group 临时目录交给主 App 后清理。
- `Features/Reader/ArchiveDocumentImporter.swift` 支持 Files 多选导入 ZIP/CBZ、RAR/CBR、7z，`ReaderCore/Archive/ArchiveReader.swift` 校验格式并复制到应用管理目录；应用也注册了 `ehviewer://` 自定义 URL 和归档文档类型。
- `AppShell/LaunchCoordinator.swift` 保证冷启动只执行一次认证恢复，并在恢复完成后进入唯一主路由。
- `Features/Auth/SignInView.swift` 将网页登录、Cookie 登录和游客模式组织为类型安全的登录路由；已有登录实现负责验证后再提交会话。
- `Features/Shell/MainNavigationView.swift` 使用 `NavigationSplitView`，在 iPhone 上自动收拢为紧凑导航，在 iPad 上保留侧栏与详情栏。
- `Features/Theme/AppTheme.swift` 统一管理跟随系统、浅色、深色和纯黑外观，选择写入普通设置存储并在重启后恢复。
- `Features/GalleryList/GalleryBrowserView.swift`、`GalleryListViewModel.swift` 与 Shell 中的共享卡片组件支持首页、订阅、热门和榜单图库，覆盖列表/自适应网格、刷新、分页、日期跳转、分类过滤、空态及失败重试。
- `Features/TopLists/TopListsView.swift` 一次加载并在本地切换 7 类榜单；榜单标题进入对应完整图库排行，条目可路由到图库、上传者或搜索列表。
- `Features/GalleryDetail/GalleryDetailView.swift` 展示完整详情、翻译标签与预览图，并聚合本地阅读进度和下载状态；下拉刷新绕过网络缓存且不会在失败时清空已有内容。
- `Features/Reader/ReaderView.swift`、`ReaderUIKitContainer.swift` 与 `ReaderViewModel.swift` 把 ReaderCore 快照接入 UIKit 阅读界面；加载、下载进度、取消、失败重试和当前页变化均由同一状态源驱动。
- `Features/Shell/ErrorPlaceholderView.swift` 将 `Domain.AppError` 映射为安全的用户文案，启动资料库初始化失败也会进入可读的占位页。
- `Domain/Ports/GalleryStoragePorts.swift` 定义不暴露绝对路径的统一读取契约；`Storage` 提供本地目录、缓存、下载目录、ZIP/CBZ、SMB 和分层组合适配器。路径在进入文件系统前统一规范化并拒绝越级，ZIP 条目校验大小与 CRC，Files SMB 读取仅在单次操作期间持有 security scope。
- `Domain/Ports/ReaderPorts.swift`、`ReaderCore/ReaderSession.swift` 与 `EHNetworking/EHReaderPageNetwork.swift` 组成可注入的阅读页流水线；每页状态和任务代次均由 actor 隔离，取消或强制重试后迟到的网络回调不能覆盖新状态。

## 本地验证
在安装完整 Xcode 的 macOS 环境中：

```sh
swift test --package-path iOS/Packages/EhViewerKit
xcodebuild -project iOS/EhViewer.xcodeproj \
  -scheme EhViewer \
  -sdk iphonesimulator \
  -destination 'platform=iOS Simulator,name=iPhone 15' \
  -configuration Debug \
  CODE_SIGNING_ALLOWED=NO test
```

CI 会执行 Package 测试和 Xcode 模拟器测试；解析器回归样本位于 `Packages/EhViewerKit/Tests/EHNetworkingTests/Resources/Fixtures/Parser/`。
