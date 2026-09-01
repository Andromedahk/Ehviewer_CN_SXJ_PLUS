# Wi-Fi 数据迁移协议

## 1. 兼容帧层

所有连接使用 TCP。发送端监听 `54321`，新端同时发布 Bonjour 服务 `_ehviewer-transfer._tcp`。帧头继续使用 Android `WiFiFrameCodec` 的版本 1，不因扩展协议升级而改变：

| 偏移 | 长度 | 字段 | 编码 |
|---:|---:|---|---|
| 0 | 4 | magic | ASCII `EHBF` |
| 4 | 1 | frame version | `1` |
| 5 | 1 | message type | `0` 错误、`1` 已接收、`2` 发送 |
| 6 | 2 | data type | UInt16，大端 |
| 8 | 4 | page index | Int32，大端 |
| 12 | 4 | page size | Int32，大端 |
| 16 | 2 | flags | UInt16，大端；bit 0 为最后分块 |
| 18 | 4 | payload length | UInt32，大端 |
| 22 | N | payload | 原始字节 |

旧数据类型保持原值：1001 快速搜索、1002 下载记录、1003 下载标签、1004 本地收藏、1005 目录清单、1006 目录 ACK、1007 文件分块。1005～1007 的字符串仍为 UInt16 UTF-8 长度加正文，文件校验仍使用小写 MD5。

## 2. v2 握手与消息

帧头版本必须保持 1，因为旧 Android 会拒绝其他值。扩展版本在 JSON 负载中协商：

| 类型 | 方向 | 内容 |
|---:|---|---|
| 1010 | 双向 SEND | 设备名、可选 session UUID、支持版本 `[2,1]`、能力列表 |
| 1011 | RECEIVED | 选定版本、session UUID、双方能力 |
| 1012 | SEND | 迁移清单：组件、相对路径、长度、整文件 SHA-256、清单 SHA-256 |
| 1013 | RECEIVED | 文件路径与接收端已持久化偏移 |
| 1014 | SEND | JSON 分块头长度、分块头、数据；头含偏移、长度、CRC32、last |
| 1015 | RECEIVED | session UUID 与清单 SHA-256，表示全部文件已复核并写入收件箱 |
| 1016 | 双向 | 可读协议错误（保留） |

能力基线为 `database`、`settings`、`downloads`、`sha256`、`crc32`、`resume`。不支持 v2 的 Android 对端仍可迁移 1001～1004 所覆盖的快速搜索、下载记录/标签、本地收藏和旧下载目录；旧协议没有完整数据库与设置消息，不得在界面伪报其他表或普通设置已迁移。

## 3. 校验与断点

- 清单摘要覆盖 session、协议版本、组件和所有有序文件项；相对路径禁止绝对路径、反斜线、空段、`.` 和 `..`。
- 每个 256 KiB 分块先验证 CRC32，再要求偏移等于已持久化长度；写入后同步文件并原子更新 checkpoint。
- 连接恢复时接收端以实际临时文件长度修正 checkpoint，再请求该偏移。整文件完成时验证 SHA-256；失败会删除该临时文件并从 0 重传。
- 发送端把 SQLite/设置快照和源路径清单保存在 session 目录；应用异常退出后任务恢复为暂停，用户继续时复用同一 session 和清单。
- 旧 Android 按 manifest MD5 只请求缺失或不匹配文件；旧协议不能表达字节偏移，因此不完整文件从第 0 块重传。

## 4. 数据快照与导入

- 数据库使用 SQLite Online Backup API，从 WAL 模式的活动连接生成一致的单文件 `eh.db`。
- 设置使用二进制 property list；键名含 cookie、password、secret、credential、authorization 或 token 的值，以及 Apple/WebKit/迁移内部键不会导出。Keychain 内容不参与迁移。
- 下载包保留 `queue-v1.json` 和画廊目录，排除维护垃圾、NAS 删除/完整性、SMB 迁移与归档任务的临时目录。旧 Android 平铺图片在接收时映射到 `originals`，其他资源映射到 `metadata`。
- 接收阶段只写 `LANMigration/Incoming/<session>/Payload`。全部 SHA-256 通过后写 `pending-v2.json`；下次启动在数据库连接、下载队列和维护 actor 创建前导入。
- 正式数据库和下载目录在替换前保存在 `LANMigration/Backups/<session>`。导入日志逐组件更新；进程在数据库、下载或设置任一步中断时，下次启动继续未完成组件，而不会启动在半导入状态上。
