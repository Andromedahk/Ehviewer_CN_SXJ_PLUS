# EhViewerKit 测试素材索引

测试资源按消费方归档，并通过 Swift Package 的 `Bundle.module` 暴露给对应的测试 Target。

| Target | 资源 | 来源/用途 |
| --- | --- | --- |
| `EHNetworkingTests` | `Resources/Fixtures/Parser/` | Android parser HTML/JSON 夹具，原样复制；`parser-fixtures.json` 记录覆盖范围 |
| `EHNetworkingTests` | `Resources/Fixtures/TagDatabase/EhTagDatabaseTest` | 标签数据库 parser 夹具 |
| `EHNetworkingTests` | `Resources/Fixtures/typical-urls.json` | URL parser 的正例、反例、站点端点和页面解析结果 |
| `DatabaseTests` | `Resources/Fixtures/Database/current-schema-v8.json` | greenDAO schema v8 的表、字段、类型、主键、索引和迁移版本 |
| `FeaturesTests` | `Resources/Fixtures/Screenshots/` | 现有 Android 页面截图，供加载/视觉回归基准使用 |
| `DownloadCoreTests` | `Resources/Fixtures/Downloads/` | 依据 `.ehviewer`、`.storage.json`、`.extag` 和页码文件名约定建立的 synthetic 目录样例 |

下载目录样例不是从用户设备导出的真实数据：仓库没有提交现成下载目录，所以这里使用固定的 `fixture-*` 标识，并同时覆盖完整 local 与不完整 SMB 两种状态。图片使用仓库内 JPEG 测试图，避免引入真实内容。

parser 夹具保留原始字节，便于和 Android 解析结果做基准对比；URL 清单只用于离线解析测试，不应被测试代码拿去发起网络请求。

## 可靠性与性能专项入口

从 `iOS/Packages/EhViewerKit` 运行 `swift test --filter Reliability`，可执行弱网、Cookie 失效、页面结构漂移、后台挂起、磁盘不足、12,000 页画廊、SMB 断线、数据库升级和增量驻留内存峰值测试。详细阈值和最近一次结果见 `iOS/Docs/可靠性与性能专项测试.md`。
