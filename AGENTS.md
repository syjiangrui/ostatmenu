# oStatMenu 开发指引

适用于整个仓库。oStatMenu 是个人自用的 macOS 菜单栏资源监控工具。用中文沟通，项目文档用 Markdown。先看 [README](README.md) 了解现有行为，按任务查阅[工程架构](docs/architecture.md)和[验证记录](docs/verification.md)。

## 先确定改动范围

- 先看 `git status -sb` 和相关差异，保留工作区已有改动。按用户要求提交和推送，构建产物留在 `dist/`、`.build/` 和 `ui/target/`。
- 保持单进程、AppKit 事件循环、Swift 采样、Rust CPUI 离屏绘图。常驻功能使用普通用户权限，默认离线。历史只驻留内存。真实进程名、PID 和排行不写入日志或文档截图。
- 优先在现有模块中完成改动。在系统调用、外部缓冲区、线程切换和跨语言边界做必要校验。内部沿用已经验证的值，避免重复兜底、空壳封装或提前搭建通用框架。
- 保留应用名 `oStatMenu`、Bundle ID `local.ostata.OstataMenu` 和已保存选项的数值含义。偏好结构变化时覆盖旧值迁移。

## 改动应该放在哪里

| 任务 | 入口与职责 |
| --- | --- |
| 接入 macOS 数据源 | [MacSensors](MonitorKit/Sources/MacSensors/) 读取 Mach、sysctl、IOKit、libproc 和 NetworkStatistics，管理系统资源的释放。实验先放在 [spikes/macos](spikes/macos/README.md) |
| 计算指标和维护历史 | [MonitorCore](MonitorKit/Sources/MonitorCore/) 定义值类型，处理单位换算、差分、采样策略和历史。用合成输入覆盖计算边界 |
| 调度和发布 | [Sampler.swift](MonitorKit/Sources/MacSensors/Sampler.swift) 的串行队列独占定时器和历史。[Controller.swift](app/App/Controller.swift) 管理策略、快照代次、页面和任务生命周期 |
| 原生菜单栏 | [StatusDisplay.swift](app/MenuBar/StatusDisplay.swift) 负责尺寸、模板图和可见字段比较。[Menus.swift](app/MenuBar/Menus.swift) 负责原生菜单 |
| 弹窗及交互 | [Surface.swift](app/Presentation/Surface.swift) 转发输入并呈现图像。[dashboard.rs](ui/src/dashboard.rs) 及其子模块负责绘制，[lib.rs](ui/src/lib.rs) 负责页面与命中测试 |
| Swift 与 Rust 传值 | 同步检查 [Panel.h](ui/include/Panel.h)、[lib.rs](ui/src/lib.rs)、[ffi.rs](ui/src/ffi.rs) 和 [PanelContent.swift](app/Presentation/PanelContent.swift)。[Surface.swift](app/Presentation/Surface.swift) 管理句柄与倍率。对齐字段顺序、位宽、枚举值和缺测语义。破坏兼容性时同步递增 `OM_ABI` 与 Rust `ABI` |

## 增加指标或详情页

先按[扩展监控功能](docs/architecture.md#扩展监控功能)选择数据路径，再检查下面几项。

1. 先明确数据来源、单位、权限、缺测和成本。瞬时值首帧可用，累计计数按单调时钟的实际间隔差分。区分缺测、空闲和实测零值。
2. 选择数据的生命周期。常驻历史进入 `Sample`，仅当前帧需要的值随 `Snapshot` 发布。本次累计量独立于历史窗口。参考[网络排行](MonitorKit/Sources/MacSensors/NetworkProcessScanner.swift)、[频率读取](MonitorKit/Sources/MacSensors/CPUFrequencyReader.swift)和[进程排行](MonitorKit/Sources/MacSensors/ProcessScanner.swift)按需启动较重的任务。暂停、切页、睡眠或关闭时停止对应工作，恢复时重建差分基线。
3. 保持菜单栏紧凑，读数变化不改变布局宽度。百分比与横条无框，CPU 历史折线和逐核柱图共用圆角框，逐核图四边内距均为 2 pt。每个逻辑核保留一个位置。
4. 弹窗复用现有配色、图表和交互。悬停读数与绘制共用同一份数据。收起时不提交 CPUI 帧。Swift 临时指针仅在调用期间有效，返回的像素在下一次修改 Rust 目标前复制。
5. 按影响范围补测试和文档。用户可见行为写入 README，数据口径和模块边界写入架构文档，实测结果及未覆盖项写入验证记录。历史评审和原型结论保留原始时间与适用范围。

## 版本规则

沿用 `主版本.次版本.补丁版本`。项目里说的「+0.1」指次版本加 1，「+0.01」指补丁版本加 1。三段都按整数计数。同一批功能只升一次，以最近已发布或已提交的应用版本为基准。

| 变更 | 处理 | 示例 |
| --- | --- | --- |
| 大功能，例如新增独立的磁盘监控模块 | 次版本加 1，补丁归零 | `0.2.1 → 0.3.0` |
| 小功能，例如为现有 CPU 监控增加频率和核心类型，或局部 UI 改进与修复 | 补丁加 1 | `0.2.0 → 0.2.1`，`0.2.9 → 0.2.10` |
| 仅改文档、测试或不改变行为的内部整理 | 通常保持版本 | `0.2.1 → 0.2.1` |

更新应用版本时，核对 [Info.plist](app/Info.plist) 的 `CFBundleShortVersionString`、[Cargo.toml](ui/Cargo.toml) 的包版本和 [Cargo.lock](ui/Cargo.lock) 中 `ostatmenu-ui` 的版本。同步 README 和验证记录，保留历史版本号和当时的测量结果。`CFBundleVersion` 是独立递增的整数构建号，同一批本地复测沿用原构建号。ABI、CPUI 依赖和原型版本独立管理。

## 按影响范围验证

从仓库根目录执行。构建脚本先编译 Rust，再让 SwiftPM 链接静态库并签名。

| 场景 | 命令或检查 |
| --- | --- |
| 构建本机应用 | `./scripts/build.sh` 生成 `dist/oStatMenu.app`。需要试用新版时退出旧进程，再执行 `open dist/oStatMenu.app` |
| 采样、UI 或桥接代码 | `./scripts/test.sh` 包含 Rust 格式、Clippy、Rust 测试、Release 构建和 Swift 测试。Swift 格式另用 `xcrun swift-format lint --strict --recursive app MonitorKit Tests scripts` 检查 |
| 菜单、交互和生命周期 | `./scripts/test.sh --smoke` 运行上述检查及桌面回归。加 `--history` 测 62 秒收起状态，按本机能力加 `--require-frequency` 和 `--require-network` 严格检查频率和网络排行 |
| 性能 | `./scripts/test.sh --smoke --profile` 单独运行[性能复测](docs/verification.md#性能复测)。固定设备、倍率和间隔，分开看进程 CPU、绘制次数与每帧耗时 |
| UI 预览 | 检查 `.build/verification/` 中的深浅色、倍率及占位状态。只更新受影响的 [docs/assets](docs/assets/) 样张。进程榜使用[网络](Tests/MenuBarTests/NetworkDetailTests.swift)、[CPU](Tests/MenuBarTests/CPUDetailTests.swift) 和[内存](Tests/MenuBarTests/MemoryDetailTests.swift) 的固定测试数据 |
| 文档或版本 | 核对 Markdown 相对链接、标题锚点、命令和版本字段，运行 `git diff --check`。报告实际执行的验证与限制 |
