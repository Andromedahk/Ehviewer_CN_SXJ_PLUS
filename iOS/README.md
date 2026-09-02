# EhViewer iOS 重写

本目录用于把现有 Android App 按功能等价原则重写为原生 iOS App。

当前阶段交付物：

- [Android → iOS 功能对照表](Docs/功能对照表.md)：页面、菜单、设置项、系统入口和后台服务的迁移基线。
- [iOS 平台与架构决策](Docs/平台与架构决策.md)：最低系统、设备范围、分发/成人内容边界、后台与 Files 策略，以及模块、并发和错误规范。
- [SQLite 数据层](Docs/SQLite数据层.md)：Android v8 表映射、迁移、事务和并发边界。
- [SMB 技术验证与接入](Docs/SMB技术验证与接入.md)：原生 SMB2/3 客户端选型、凭据边界、连接池、缓存、下载提交、双向迁移、完整性修复与真机验收清单。
- [构建与发布检查表](Docs/发布检查表.md)：版本、自动测试、Ad Hoc 内部包、签名 Secret、变更记录和发布门禁。
- 应用外壳：启动恢复、网页登录/Cookie 登录路由、游客模式、iPhone/iPad 主导航、浅色/深色/纯黑主题、首页/订阅/热门/排行榜真实业务、图库列表/网格组件和统一错误占位页。
- 基础设置：主题、标题/列表、缩略图、语言、阅读、下载、SMB 存储、代理、Hosts、DoH 和网络连接参数表单；设置通过 SettingsStore 持久化，SMB 密码只进入 Keychain，网络配置由 EHNetworking 校验并可重建 URLSession。
- 多语言与无障碍：Features 资源包包含 Android 对应的 10 个界面语言、分类颜色/图标映射和带来源校验元数据的标签翻译种子；常用导航、设置、分类、标签与图库卡片支持本地化、VoiceOver、Dynamic Type 和浅色/深色/纯黑外观。
- ReaderCore：按 SpiderQueen/SpiderDen 语义实现逐页状态机、预览 Token/show key 获取、缓存优先、流式下载、失败重试、取消防陈旧回调、方向预读和 `.ehviewer` 阅读进度恢复。
- DownloadCore：使用 Background URLSession 和 BGProcessingTask 管理图库下载；支持持久化队列、1/3/5/7 并发、单项/全部暂停继续、断点续传、有限自动重试、原图/普通图选择，以及冷启动后与系统任务对账。选择 SMB 时先完成本地下载，再经可恢复日志上传远端暂存目录并原子提交；下载页还可恢复遗失列表项、检查无效完成项、修复目录绑定，并以可续跑日志安全清理冗余目录。SMB 维护页支持本地与 NAS 逐画廊双向迁移、NAS 完整性检查和持久化删除队列；删除时先记录任务再清理本地，远端目录移入 `DEL`，离线后由网络恢复、BGProcessingTask 或下次启动继续。本地完成画廊还可逐个流式写入 Files 可见 ZIP，任务支持进度、暂停/取消、重启恢复、文件名清理和写入前剩余空间检查。
- 阅读器 UI：以 SwiftUI 路由承载 UIKit `UICollectionView`/`UIScrollView`，支持分页与连续模式、左右/上下方向、捏合与双击缩放、五种开页锚点、快速跳页和旋转保持；全屏、亮度、常亮、时钟、电量、页码及后台预览遮罩均由阅读器生命周期管理。图片通过 ImageIO 解码及视口降采样，不移植 Android OpenGL 路径。
- `EhViewer.xcodeproj`：基于以上决策创建的 Xcode 工程；包含 Debug、Release 和 Internal（Ad Hoc）配置。GitHub Actions 自动运行 Swift Package/Xcode 测试；手动或 `ios-v*` 标签流程使用 CI Secret 临时 Keychain 生成签名内部 IPA，仓库不保存证书或 Profile。

已确定的基线：iOS/iPadOS 17.0，iPhone + iPad Universal App，Swift 6、SwiftUI、SQLite、URLSession、Background URLSession、Keychain、LocalAuthentication、BackgroundTasks、UniformTypeIdentifiers。

工程按 `AppShell`、`Domain`、`Database`、`EHNetworking`、`ReaderCore`、`DownloadCore`、`Storage`、`Features` 划分；依赖方向和跨模块规则以架构决策文档为准。全功能版默认以源码自签名和登记设备测试交付，不以 App Store、TestFlight 外部测试或欧盟替代分发绕过成人内容政策。

任何 iOS 功能的新增、删减或行为变化，都应先更新功能对照表及验收方式，再进入实现。

统一存储读取边界已落地：本地目录、缓存、下载目录、ZIP/CBZ、RAR/CBR、7z 和 SMB 均通过 `GalleryStorageReader` 暴露一致的列举、属性、完整/分段读取能力；原图、缩略图和元数据为独立命名空间，可组合成“原图在 SMB、缩略图在缓存、元数据在本地”的逻辑图库。外部 SMB 目录支持经系统 Files/File Provider 短时授权和协调读取，原生 SMB 客户端则接入同一传输协议。

原生 SMB 后端使用 AMSMB2 4.0.3 连接 SMB2/3，共享配置与 Keychain 凭据分离；每个配置档复用串行会话，空闲或异常后失效重连。设置页的“测试并保存”使用隔离会话执行建目录、写入、读回和删除探针，测试失败不会替换现有配置。远程原图采用受容量限制的本地读穿缓存；图库下载只有在所有页本地校验完成后才上传 `.ehviewer-staging`，按大小复核后以同一共享内移动提交到正式目录，并通过持久化日志处理应用中断。

本地与 NAS 迁移由独立 actor 串行处理画廊，并在复制、绑定切换和源清理之间写入原子 checkpoint。本地到 NAS 复用远端暂存/提升协议；NAS 到本地使用可续写的 `.ehmigrate.part` 分段文件。目标校验完成前不会改变 SQLite 与下载队列绑定，绑定切换完成前不会删除源原图；应用重启后任务以暂停状态恢复，可从当前画廊继续。

NAS 完整性维护以当前配置下“已完成且绑定到该 NAS”的下载为期望集合，核对远端画廊总数、精确目录名、原图数、本地 Android 兼容 `.ehviewer` 和 `.storage.json`。报告逐项原子保存，取消或重启后仍可查看。删除修复先持久化移入 `DEL` 的任务再移除本地记录；重新下载必须先强制刷新 EH 详情，验证失败时不移动 NAS 文件，验证成功后沿用同一 SMB 配置重建下载队列。

NAS 删除由独立持久队列串行执行。普通下载删除和完整性修复都会先原子写入 profile、目录名、gid 与创建时间，写入失败时保留本地文件及数据库绑定；写入成功后本地可立即清理。远端使用同 share 内原子 move 进入 `DEL`，名称冲突时生成稳定后缀，源已不存在视为先前操作已完成。失败任务记录次数、错误和指数退避，并由网络状态变化、系统网络约束后台任务、手动重试或冷启动恢复触发。

在线阅读页由 `ReaderSession` actor 统一持有状态：启动时恢复 Android 兼容的 `.ehviewer` 元数据，页面按“阅读缓存 → 下载目录/归档/SMB → 网络”查找；网络路径先取页面 Token，再以 HTML 获取 show key、后续优先走 `showpage` API，Key mismatch 会清空 key 并回退 HTML。SMB 命中会暂存到本地阅读缓存，当前页变化会原子保存进度并按阅读方向重排预读。

阅读器界面由 `ReaderView` 接入详情页的“开始/继续阅读”和预览图指定页入口。分页与连续模式共用 `UICollectionView`，单页 `UIScrollView` 负责捏合、双击、图片内平移及左上/右上/左下/右下/中心初始锚点；方向或屏幕尺寸变化会保留当前页，页面进度同时写回 `.ehviewer` 和 SQLite 书签。进入阅读器时按设置应用全屏、亮度和常亮，失焦或退出时恢复进入前的系统状态；切到后台前在窗口顶层覆盖隐私遮罩，任务切换器不会保留阅读图片。应用级隐私保护由 `PrivacyGuardModel` 统一处理启动锁、后台重锁、任务切换器遮罩和录屏/镜像遮挡，首次启动的分析授权由 `AnalyticsConsentView` 展示并持久化。

下载维护会对账 SQLite、队列、目录、`.ehviewer` 与实际页文件，可恢复遗失项、规范化旧目录并修复绑定/无效状态；冗余删除使用原子清理日志，应用被终止后会在下次启动继续收敛，不会把仍可恢复的目录当作垃圾删除。

## 工程骨架

本目录基于 `Docs/平台与架构决策.md` 创建 Swift/Xcode 工程；当前已完成 SQLite 数据层，以及请求头、Cookie、重定向、取消、超时、重试、缓存、错误映射、E/EX 路由、原生代理、Hosts/DoH 解析与站点切换组成的网络层。登录层支持手工 Cookie、受限域名 WKWebView、E/EX 站点验证、WKWebView/URLSession 双向 Cookie 同步、Keychain 恢复及完整退出。首页、订阅、热门和排行榜已接入真实网络仓库；列表支持下拉刷新、自动游标/页码分页、失败重试、去重、页码与日期跳转、十类组合筛选，以及可持久化的列表/网格模式。搜索已接通普通/订阅/上传者/标签范围、完整高级参数、多标签精确语法、历史与本地标签建议、图片 multipart 上传，并可在重启后恢复最后一次搜索结果和分页游标。详情页现已接通远程收藏、完整评论与编辑/投票、评分、My Tags、Torrent、H@H 和 Archiver 请求；Torrent 与站点归档以流式文件传输保存到 Files 可见的 `EhViewer Downloads`，并支持系统分享/导出。ReaderCore 已接通在线页 Token、缓存/下载目录/归档/SMB 命中、图片下载、取消重试、预读和进度恢复；UIKit 阅读器已接通分页/连续、三向布局、缩放、快速跳页、旋转与系统控制。本地阅读支持图片目录与 ZIP/CBZ、RAR/CBR、7z，Files 导入后按自然顺序直接进入同一阅读器，并保留独立阅读进度。图库下载已接通详情页与下载页，Background URLSession 持有页面传输，队列 manifest、断点、重试次数、原图偏好和实时进度均可跨启动恢复，BGProcessingTask 负责系统择机补充待处理任务；完成的本地图库可在下载设置中建立逐画廊 ZIP 队列，流式归档到 `Documents/EhViewer Downloads/Gallery Archives`。在线阅读可按设置把实际读到的页面原子转入正式下载目录；完整下载随后会复用正式页和阅读缓存，仅补齐缺页，并通过页级抢占避免前台与后台重复下载，阅读位置和页面 Token 也随任务跨启动恢复。上述请求按 Android 字段执行契约测试，解析仍使用同步 fixture 回归；自动翻页、页面导出等其余增强项继续按功能对照表迁移。

高级网络能力遵守 iOS 公开 API 边界：iOS 17 起 HTTP CONNECT 与 SOCKSv5 代理会直接配置到 URLSession；自定义 Hosts 和 DoH 可按“自定义 → 内置 E/EX → DoH → 系统 DNS”的顺序解析并用于健康检查。URLSession 不提供安全注入逐请求 DNS 结果或独立覆盖 HTTPS SNI/校验名的公开接口，因此后两者会明确报告为诊断能力，域名前置会明确回退普通 HTTPS，绝不通过伪造 `Host` 或关闭 TLS 校验制造“已启用”的假象。

## 工程结构

```text
iOS/
├── EhViewer.xcodeproj/             # AppShell App Target + AppShellTests
├── AppShell/                       # SwiftUI 入口、组合根、Info.plist、OSLog 实现
├── AppShellTests/                  # Xcode 单元测试 Target
├── Configurations/                 # Base / Debug / Release / Internal / Version xcconfig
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
- `Internal` 配置只用于封闭 Ad Hoc QA；版本号统一由 `Configurations/Version.xcconfig` 管理，`Scripts/validate-release.sh` 在 CI 中执行发布前检查
- `UIFileSharingEnabled` 与 `LSSupportsOpeningDocumentsInPlace` 已按平台决策写入 Info.plist

## 应用外壳

- Features/Search/GallerySearchView.swift 提供关键词、普通/订阅/上传者/标签搜索范围、分类多选、最低评分、页数范围、历史/标签建议和快速搜索入口；多标签使用 Android 的精确命名空间语法，高级参数按 ListUrlBuilder 字段生成请求。
- Features/Search/ImageSearchView.swift 与 EHNetworking/GalleryImageSearchRequestBuilder.swift 支持相似度、仅封面、已删除图库选项，并按 Android 字段构造图片 multipart 上传；SearchSessionStore.swift 保存最后一次文字/图片搜索的列表快照和分页游标，恢复时不保存或重传原图。
- Features/Search/SavedSearchesView.swift、SavedSearchesEditor 与 Features/Tags/TagSelectorView.swift 支持快速搜索新增/执行/重名校验/删除/排序，以及分组标签选择、本地译名、选择 chips 和确认回填。
- Features/Favorites/FavoritesView.swift、Features/History/HistoryView.swift 与 Features/Bookmarks/BookmarksView.swift 提供本地收藏、浏览历史和阅读书签的离线列表、关键词搜索、手动新增/编辑、单条删除和清空；Features/Filters/FilterRulesView.swift 支持过滤规则搜索、CRUD、启停，Features/Comments/CommentBlacklistView.swift 支持评论用户黑名单搜索和 CRUD，页面均提供错误重试。
- 系统入口已统一接入：`AppShell/DeepLinkRouter.swift` 转发 Universal Link、网页 URL、分享文本/图片、剪贴板和 Files 文件；`Features/Shell/ExternalEntryRoute.swift` 负责安全解析与规范化，`Features/Shell/ClipboardLinkAction.swift` 只在用户点击时读取剪贴板。
- `AppShell/ShareExtension/ShareViewController.swift` 接收文本、网页 URL 和图片分享；文本进入关键词搜索，图片以相似扫描并显示已删除图库为默认选项，通过 App Group 临时目录交给主 App 后清理。
- `Features/Reader/ArchiveDocumentImporter.swift` 支持 Files 多选导入图片目录、ZIP/CBZ、RAR/CBR、7z，复制后立即校验并可直接打开同一 `ReaderView`；`Storage/LocalGalleryStorage.swift` 负责自然排序、页源桥接、损坏/加密归档识别及安全大小上限，应用也注册了 `ehviewer://` 自定义 URL 和归档文档类型。
- `AppShell/LaunchCoordinator.swift` 保证冷启动只执行一次认证恢复，并在恢复完成后进入唯一主路由。
- `Features/Auth/SignInView.swift` 将网页登录、Cookie 登录和游客模式组织为类型安全的登录路由；已有登录实现负责验证后再提交会话。
- `Features/Shell/MainNavigationView.swift` 使用 `NavigationSplitView`，在 iPhone 上自动收拢为紧凑导航，在 iPad 上保留侧栏与详情栏。
- `Features/Theme/AppTheme.swift` 统一管理跟随系统、浅色、深色和纯黑外观，选择写入普通设置存储并在重启后恢复。
- `Features/GalleryList/GalleryBrowserView.swift`、`GalleryListViewModel.swift` 与 Shell 中的共享卡片组件支持首页、订阅、热门和榜单图库，覆盖列表/自适应网格、刷新、分页、日期跳转、分类过滤、空态及失败重试。
- `Features/TopLists/TopListsView.swift` 一次加载并在本地切换 7 类榜单；榜单标题进入对应完整图库排行，条目可路由到图库、上传者或搜索列表。
- `Features/GalleryDetail/GalleryDetailView.swift` 展示完整详情、翻译标签与预览图，并聚合本地阅读进度和下载状态；下拉刷新绕过网络缓存且不会在失败时清空已有内容。
- `Features/Reader/ReaderView.swift`、`ReaderUIKitContainer.swift` 与 `ReaderViewModel.swift` 把 ReaderCore 快照接入 UIKit 阅读界面；加载、下载进度、取消、失败重试和当前页变化均由同一状态源驱动。
- `Features/Shell/ErrorPlaceholderView.swift` 将 `Domain.AppError` 映射为安全的用户文案，启动资料库初始化失败也会进入可读的占位页。
- `Domain/Ports/GalleryStoragePorts.swift` 定义不暴露绝对路径的统一读取契约；`Storage` 提供本地目录、缓存、下载目录、ZIP/CBZ、RAR/CBR、7z、SMB 和分层组合适配器。路径在进入文件系统前统一规范化并拒绝越级，归档限制单项/总展开大小，ZIP 与 7z 校验条目校验和，Files 权限仅在导入复制期间持有。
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

GitHub Actions 工作流位于 `.github/workflows/ios.yml` 与 `.github/workflows/ios-internal.yml`：普通推送/PR 自动测试；手动触发或 `ios-v<version>` 标签触发签名 Ad Hoc 内部包。签名 Secret 和 Profile 配置见 [构建与发布检查表](Docs/发布检查表.md)。

CI 会执行 Package 测试、Xcode 模拟器测试和 `Internal` 无签名编译；解析器回归样本位于 `Packages/EhViewerKit/Tests/EHNetworkingTests/Resources/Fixtures/Parser/`。
