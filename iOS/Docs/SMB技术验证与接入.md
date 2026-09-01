# SMB 技术验证与接入

## 目标与结论

iOS 原生 SMB 后端采用 AMSMB2 4.0.3，通过 Swift Package Manager 以动态 framework 接入。该路径支持 SMB2/3、SMB3 加密、目录操作、完整/分段读取、上传和同共享内移动，能够覆盖 Android `SmbProfile`、`SmbSessionManager` 与 `SmbStorage` 的核心合同。系统 Files 已挂载的 SMB 仍保留为只读 File Provider 路径，不与原生凭据或连接池混用。

库与版本依据：

- AMSMB2 项目与 API：https://github.com/amosavian/AMSMB2
- 4.0.3 发布记录：https://github.com/amosavian/AMSMB2/releases/tag/4.0.3
- Swift Package 动态 library 声明：https://github.com/amosavian/AMSMB2/blob/4.0.3/Package.swift

AMSMB2 所封装的 libsmb2 使用 LGPL 2.1。App 必须保留动态链接与相应许可证声明；不得在发布配置中把它改为静态合并。

## 技术验证记录

2026-09-01 已完成以下本地验证：

1. SwiftPM 能解析并编译 AMSMB2 4.0.3，libsmb2 的 SMB3 加密、读写、目录和连接源码进入构建。
2. `SMBStorageBackendTests` 通过内存 SMB 服务器验证配置探针、Keychain 隔离、连接池复用、远端暂存、旧目标备份、原子提升、读穿缓存命中，以及本地与 NAS 双向迁移、异常跳过、取消和重启续传。
3. `DownloadCoreTests` 验证完整下载自动进入 SMB 提交阶段，成功后清除本地原图，并由阅读器从 SMB 后端读取。
4. EhViewer Debug 模拟器产物同时通过 arm64 与 x86_64 构建，`AMSMB2.framework` 被嵌入 App。
5. 完整 Swift Package 回归共 181 项测试通过。

上述结果验证的是客户端集成和业务语义，不代替真实 NAS 兼容性测试。仓库中没有可用的服务器地址和凭据，因此没有声称已经连接用户 NAS。

## 配置与凭据

`SMBStorageProfile` 只包含名称、主机、端口、共享名、基路径、用户名、域、超时与 SMB3 加密要求。配置档以版本化 JSON 写入 `SettingsStore`；密码以 `SecureStorageKey.smbPassword(profileID:)` 单独写入 Keychain，不进入 UserDefaults、SQLite、导出或日志。

设置页可新增、编辑、删除、测试和选择配置档。编辑时密码留空表示保留原 Keychain 值；新建配置允许空字符串以支持 guest share。保存前使用临时会话执行：

1. 连接指定 share；
2. 在 base path 下创建随机探针目录；
3. 写入一个字节并读回核对；
4. 删除探针目录；
5. 全部成功后才保存配置并使旧池化连接失效。

## 连接、路径与目录操作

`SMBConnectionPool` 按 profile ID 管理串行 session slot。同一配置的列举、属性、读取、建目录、删除、移动、写入和上传复用会话；使用前通过 echo 检查连接，配置变化、错误失效或 120 秒空闲后断开。网络中断时仅列举、属性和读取等幂等操作自动重建连接并重试一次，写入、移动和删除依靠上层日志重放，避免不确定提交后重复修改。

所有服务器相对路径先经过 `GalleryResourcePath` 规则规范化，拒绝绝对路径、空组件和 `..` 越级。递归建目录逐级确认已有项确实为目录；文件与目录冲突会停止操作。

## 远程读取缓存

`SMBCachedResourceTransport` 把远端原图完整读取写入 `Library/Caches/EhViewer/SMB`，索引与内容都排除系统备份。缓存键使用路径 SHA-256，不把服务器路径直接当本地文件名；命中时核对本地字节数，超过验证窗口后重新查询远端描述并刷新。分段请求只复用已有完整缓存，不会为了小范围读取强制下载整个远端文件。容量超限时按最近访问时间淘汰，缓存永远不是正式下载的唯一副本。

## 下载暂存、提交与恢复

选择 SMB 配置后，新任务会把 profile ID 固定写入下载 checkpoint，任务中途修改全局选择不会改变目标。Background URLSession 仍先把每一页下载到 App 管理的 `<gid>/originals`，以保留系统后台下载、断点续传和本地校验能力。全部页面完成后进入“正在写入 NAS”：

1. 建立持久化提交日志；
2. 上传到 `.ehviewer-staging/<唯一 ID>/originals`；
3. 每页上传后查询远端大小，已验证文件可在重启后跳过；
4. 若正式目录已存在，先移动到 `.ehviewer-backup`；
5. 将完整暂存目录以同一 share 内 move 原子提升为正式 `<directoryName>`；
6. 删除备份与日志，更新 SQLite 绑定为 SMB，再清除本地原图；缩略图和元数据继续留在本地。

若应用在步骤 4～5 之间终止，恢复逻辑会根据正式目录、暂存目录和备份目录的实际状态完成提升或还原备份。暂停/取消会保留可继续使用的日志与已上传文件；删除任务会清理正式目录及关联暂存、备份。

## 本地与 NAS 双向迁移

SMB 设置页的维护入口可把已完成下载按画廊从本地移到指定 NAS 配置，也可把属于该配置的 NAS 下载移回本地。迁移只移动 `originals` 原图；缩略图、标签、`.ehviewer` 元数据和 SQLite 始终保留在 App 管理目录。

`StorageMigrationCoordinator` 使用版本化、原子写入的 `task-v1.json` 保存任务和每个画廊的 `pending → copying → readyToSwitch → cleanup → completed` 检查点：

1. 本地到 NAS 复用远端暂存、逐文件大小校验、备份和原子提升；只有远端正式目录就绪后才同时更新 SQLite 绑定与 DownloadCore checkpoint，再删除本地原图。
2. NAS 到本地按 1 MiB 分段写入 `<文件名>.ehmigrate.part`；重启后以实际临时文件长度继续，完整大小核对成功后原子改名，再切换绑定并删除远端源画廊。
3. 同一时刻只迁移一个画廊。画廊完成后立即持久化，因此后续异常、暂停、取消或进程退出不会回滚已经完成的画廊。
4. 缺目录、空画廊和无效空文件可自动跳过；关闭自动跳过后任务停在该 gid，可手动跳过再继续。网络、权限、空间不足和损坏等错误保留现场并允许重试。
5. 暂停会等待当前分段 I/O 安全结束并保留临时文件；取消会保留已完成画廊，但清除当前未提交的远端暂存或本地 `.part`。启动恢复时未完成的运行任务转为“已暂停”，由用户确认继续。
6. 重复执行具有幂等性：任务只选择当前绑定仍属于源存储的完成项，已迁移项目不会再次进入队列；目标同尺寸文件和远端已校验上传也会复用。

迁移开始前 DownloadCore 会暂停下载队列，避免后台下载与迁移同时修改同一画廊。SMB 文件复制属于前台维护任务；iOS 不保证第三方 SMB 连接在 App 挂起后继续，状态会落盘而不会把“等待系统调度”误报为已完成。

## 真机 NAS 验收清单

全面发布前需要使用至少一台真实 iPhone/iPad 和目标 NAS 执行：

- SMB 2.x 与 SMB 3.x share；启用和禁用“要求加密”。
- 正确密码、错误密码、guest、域账号、非 445 端口。
- 空 base path、多层 base path、中文/日文/emoji 文件名及长路径。
- Wi-Fi 断开、NAS 重启、IP/DNS 变化、应用挂起与强制终止后的继续提交。
- 已有同 gid 目录覆盖、暂存/备份残留、空间不足、只读 share 和配额耗尽。
- 单页大文件、整本大图库、缓存超过上限、重复阅读和分段读取。
- 下载完成后的页数/字节核对、阅读随机跳页、删除与重启后 SQLite 绑定一致性。

设置页“测试并保存”可作为每个实际配置的第一道门槛；测试失败不会替换当前可用配置。
