# SQLite 数据层

- 状态：已实现
- Schema 版本：9（v1～v8 与 Android 对齐，v9 为 iOS 本地标签扩展）
- 代码位置：`Packages/EhViewerKit/Sources/Database`

## 1. 边界

`Domain` 定义不可变、可 `Sendable` 的持久化记录及 `DownloadRepository`、`LibraryRepository`、`SearchRulesRepository`、`LocalGalleryTagRepository`。`Database` 提供 `SQLiteDataStore` 作为这些协议的实现；上层功能只依赖 `Domain`，不接触 SQLite 类型。

`DatabaseWriter` actor 是 SQLite 连接、写事务和迁移的唯一所有者。连接不会越过 actor 隔离边界，查询结果会先转换为值类型再返回。

## 2. 表与能力

| 表 | 能力 |
|---|---|
| `DOWNLOADS` | 下载快照、状态、顺序、Collection、归档 URI、可离线展示的标签 JSON |
| `DOWNLOAD_LABELS` | Collection 新增、重命名、删除和排序 |
| `DOWNLOAD_DIRNAME` | gid 到目录名、存储类型、SMB 配置的绑定 |
| `Gallery_Tags` | 图库标签命名空间和更新时间 |
| `HISTORY` | 浏览历史、模式、时间排序和上限裁剪 |
| `QUICK_SEARCH` | 完整搜索条件、页数范围和排序 |
| `LOCAL_FAVORITES` | 本地收藏、标题搜索 |
| `BOOKMARKS` | 图库阅读页书签 |
| `FILTER` | 过滤模式、文本和启停状态 |
| `Black_List` | 评论用户黑名单及原因信息 |
| `LOCAL_TAG` / `LOCAL_TAG_SEARCH` | 规范化标签行和按 gid 聚合的离线模糊搜索文本 |
| `LOCAL_TAG_UPDATE_TASK` / `LOCAL_TAG_UPDATE_ITEM` | 旧下载批量标签更新的范围、状态、队列和逐项检查点 |

原有字段名称和 SQLite 类型保持 Android v8 兼容；`SIMPLE_TAGS` 和 `LOCAL_TAG*` 是无损升级的 iOS v9 扩展，`SCHEMA_MIGRATIONS` 是迁移审计表。

## 3. 迁移

启动打开数据库时自动在单个事务中从 `PRAGMA user_version` 顺序执行到 v9：

1. v1 创建下载、标签、目录、历史、快速搜索、收藏和书签基础表。
2. v2 创建过滤表。
3. v3 为过滤规则增加 `ENABLE`，旧记录默认启用。
4. v4 为快速搜索增加 `PAGE_FROM`、`PAGE_TO`，旧记录默认 `-1`。
5. v5 创建黑名单。
6. v6 创建图库标签表。
7. v7 为下载增加 `ARCHIVE_URI`。
8. v8 为目录绑定增加 `STORAGE_TYPE`、`STORAGE_PROFILE_ID`，旧记录回退为本地存储。
9. v9 为下载增加 `SIMPLE_TAGS`，并创建本地标签索引及可恢复更新任务表。

迁移前拒绝比当前实现更新的 schema。每一步都会检查表和列是否已存在，以兼容 Android 曾经出现的“版本号已更新、单个 `ALTER TABLE` 未完成”数据库；任何失败都会回滚整个迁移。

## 4. 事务与并发

- 普通写入依赖 SQLite 单语句原子性；标签重命名/删除、下载与目录解绑、本地标签替换、任务建队、历史写入与裁剪、列表重排均显式使用事务。
- `withTransaction` 可组合多个仓储调用；嵌套事务使用 savepoint，闭包抛错时完整回滚。
- actor 串行化同一数据库的访问；连接同时以 `SQLITE_OPEN_FULLMUTEX` 打开，设置 5 秒 busy timeout。
- 文件数据库启用 WAL 和 `synchronous=NORMAL`。正式库位于 `Library/Application Support/EhViewer/eh.db`，不暴露在 Files 活动目录中。
- 下载任务冷启动后可调用 `recoverInterruptedDownloads()`，把无法继续持有执行上下文的 waiting/downloading 状态恢复为 none，再由协调器对账。

事务闭包是同步且 actor-isolated 的，不能在持有 SQLite 事务时等待网络或文件操作，避免长事务和 actor 重入。
