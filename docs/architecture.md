# oStatMenu 工程架构

**oStatMenu 常驻监控 CPU、内存、网速和本次累计流量，按需显示频率、核心类型和进程排行。** Swift AppKit 持有菜单栏与系统弹窗，Swift 后台队列读取系统计数，Rust 静态库使用 CPUI 绘制面板。全程只有一个进程和一个系统事件循环。项目说明和测试记录均使用 Markdown。

[使用说明](../README.md) · [开发与版本规则](../AGENTS.md) · [测试和已知限制](verification.md) · [前期技术选型](feasibility.md)

![从 macOS 系统计数到 CPUI 弹窗的数据流](assets/architecture.svg)

## 代码入口

| 模块 | 负责什么 |
| --- | --- |
| [Package.swift](../Package.swift) | SwiftPM 构建三个 Swift 运行模块并链接 Rust 静态库。macOS 部署目标 13.0 |
| [MonitorCore](../MonitorKit/Sources/MonitorCore/Samples.swift) | 纯值类型，处理 CPU 权重、[内存分项](../MonitorKit/Sources/MonitorCore/Memory.swift)、[网卡差分与累计](../MonitorKit/Sources/MonitorCore/Network.swift)、历史上限与采样策略。没有 UI 依赖 |
| [MacSensors](../MonitorKit/Sources/MacSensors/SystemSensors.swift) | 读取 CPU、网络和[内存](../MonitorKit/Sources/MacSensors/MemorySensors.swift)。[核心映射](../MonitorKit/Sources/MacSensors/CPUTopology.swift)和[频率订阅](../MonitorKit/Sources/MacSensors/CPUFrequencyReader.swift)使用 IOKit 和 IOReport |
| [Sampler](../MonitorKit/Sources/MacSensors/Sampler.swift) | 串行队列管理定时器、CPU 与网卡基线、历史和按需订阅，发布不可变快照 |
| [ProcessScanner](../MonitorKit/Sources/MacSensors/ProcessScanner.swift) | 独立 actor 扫描可读进程，分别计算 CPU 使用率或内存占用。生命周期跟随详情页 |
| [NetworkProcessScanner](../MonitorKit/Sources/MacSensors/NetworkProcessScanner.swift) | 在采样队列按需读取 TCP 和 UDP 连接的收发计数，按所选接口筛选后生成进程网速排行 |
| [Controller](../app/App/Controller.swift) | 运行在主线程，管理系统事件、能源策略、暂停、屏幕和弹窗生命周期 |
| [MenuBar](../app/MenuBar/Menus.swift) | 管理原生操作菜单和[菜单栏模板图](../app/MenuBar/StatusDisplay.swift)。按钮宽度由显示组合及 CPU、内存样式决定 |
| [Surface](../app/Presentation/Surface.swift) | 管理 NSView 输入、离屏句柄与倍率，合并绘制请求，将图像交给 CALayer |
| [PanelContent](../app/Presentation/PanelContent.swift) | 将快照和排行转成 C 结构，管理临时数组的借用范围，将 Rust 返回的像素复制为 CGImage |
| [Rust UI](../ui/src/dashboard.rs) | CPUI 0.4.3 绘制双向网速曲线、[累计流量和网速排行](../ui/src/dashboard/network.rs)、[内存概览和详情](../ui/src/dashboard/memory.rs)、[CPU 历史与核心分组](../ui/src/dashboard/cpu.rs)和[进程排行](../ui/src/dashboard/processes.rs)。[FFI 模块](../ui/src/ffi.rs)集中处理外部指针 |
| [构建脚本](../scripts/build.sh) | 通过 Cargo、SwiftPM、iconutil 和本地临时签名生成独立应用包，附带 CPUI 许可证与 NOTICE |

## 当前设计取舍

- **常驻采样只做必要的事。** 一个计时器负责常驻指标，发布最新快照。进程扫描、频率和网络连接统计跟随详情页启停。这样可以在首次打开弹窗时展示历史，同时限制收起后的工作量。
- **保留短历史数组。** 最快的固定采样周期为 1 秒，历史上限 301 份。顺序数组方便做时间加权和跨语言传值。若日后提高采样频率或延长历史，先测量裁剪和快照复制成本，再决定是否引入环形缓冲。
- **跨语言只共享调用期间的指针。** CPUI 会复用离屏目标，Core Animation 可以异步读取图像。变化帧保留一次明确的像素复制，静止画面复用图像。优先减少[重复绘制](verification.md#性能复测)。
- **隔离系统兼容性风险。** 频率和进程网速依赖非公开接口，封装在 `MacSensors` 内。无法订阅时相应读数缺测，基础监控继续运行。

## 扩展监控功能

先根据数据需要保留多久、何时展示来选择采样路径。历史、累计值与最新读数由 `Sampler` 随快照发布。进程排行独立交给 `Surface`，不进入历史。

| 需要什么 | 放在哪里 | 已有例子 |
| --- | --- | --- |
| 收起后仍需连续采样的历史 | `Monitor.record` 生成 `Sample`，与其他指标共用时间戳、分段和历史窗口 | CPU 负载、网速、物理内存 |
| 跨历史窗口的累计值 | `Monitor` 保留各接口的累计字节，每个快照只发布选定范围的合计值 | `Snapshot.totals` |
| 跟随采样周期的异步列表 | `Sampler` 在详情可见时订阅，控制器按代次接收回调 | `NetworkProcessScanner` 的网络排行 |
| 仅当前页面需要的最新值 | `Sampler.configure` 根据页面和暂停状态启停，放入 `Snapshot` 的独立字段 | `Snapshot.clocks` |
| 查询较慢、刷新周期独立的列表 | 在后台任务读取，主线程接收结果。关闭、切页或暂停时取消任务，拒绝迟到的结果 | `ProcessScanner` 的 CPU 与内存排行 |
| 运行期间稳定的硬件信息 | 首次需要时建立映射，按逻辑编号复用 | `CPUTopology.host` |

例如增加磁盘监控时，卷容量是瞬时值，设备读写速率需要两次累计计数。若只在详情展示容量，按需读取即可。要在打开弹窗时立即显示前一分钟的读写曲线，就需要在收起时保留设备级差分历史。设备切换只重建对应的基线，保留 CPU、内存和网络历史。具体设想见[后续指标](#后续指标)。

新增页面时，先定义数据与空值语义，再对齐 `Panel.h` 和 Rust 的输入布局。由 `Surface.Page` 与 Rust `Page` 共同标识页面，`om_action` 返回动作，`Controller` 执行导航与采样配置。让快捷键和鼠标经过同一条动作路径。用固定数据验证绘制，再通过[桌面回归](verification.md#如何复测)检查点击、返回、暂停和关闭。

## 采样与数据契约

后台队列独占一个 `DispatchSourceTimer`、两组计数基线和一份历史。每轮读取 CPU、内存与网卡计数，以单调时钟计算间隔。`Monitor.record` 写入历史后，`Sampler` 通过 `AsyncStream(bufferingPolicy: .bufferingNewest(1))` 发布快照。主线程繁忙时只接收最新快照，历史仍保留中间采样。

- `Sample` 保存时间、可选 CPU 负载、上下行速率、内存快照及分段标记。CPU 使用 0–1 比例，网速使用 B/s。采样层用 `nil` 表示缺测，菜单栏的整数负载和 C 接口的图表输入以负值标记缺测，界面将其与实测为零分开。
- `Snapshot.interfaces` 是当前可选的网卡名称列表。用户选定的统计范围保存在 `SamplingPolicy.scope`。控制器每次提交策略时递增代次，只接收同一代次的快照。即使暂停，队列也能重新发布清除旧网络数据后的 CPU 和内存历史。
- 历史最多 301 份，且限于最近 300 秒。两个时间窗口共用历史。对网速和 CPU，第 0 列位于最右侧，代表最新时间段。1 分钟图分为 60 列，5 分钟图分为 76 列。
- CPU 和网速样本代表上次采样到本次采样之间的时间段。`bins` 按它与各列重叠的时长分别加权计算 CPU 和网速，缺测时长不进入分母。悬停时直接读取绘制该列的 `Column`，标记对齐列中心，标题显示时间范围。空列保持缺测，移出图表恢复最近一次采样值。

### CPU

从 `host_processor_info(PROCESSOR_CPU_LOAD_INFO)` 复制每个逻辑核的用户、系统、空闲和 nice 累计 tick。函数返回后释放 Mach 数组与 host port。用户态包括 nice。整机使用率按所有核的忙碌 tick 增量之和除以总 tick 增量之和计算，逐核使用各自的分母。

拓扑变化、计数倒退和分母为零时不发布虚假读数。总览和菜单栏按 Mach 下标排列。详情分组后保留同一套从 1 开始的显示编号，悬停时显示该核的负载与频率。

#### 核心类型和频率

- [CPUTopology](../MonitorKit/Sources/MacSensors/CPUTopology.swift) 首次打开 CPU 详情时建立静态映射。通过 `PROCESSOR_BASIC_INFO.slot_num` 对齐设备树的 `logical-cpu-id`，核对 `cluster-type` 与 [Apple 的处理器性能档位](https://developer.apple.com/documentation/kernel/1387446-sysctlbyname/determining_system_capabilities)名称及数量。匹配失败保留数字编号。本机 M6 的 E 对应能效核 1–6，P 对应超级核 7–8，M 对应性能核 9–12。这是实测的设备树编码，其他芯片可能不同。
- [CPUFrequencyReader](../MonitorKit/Sources/MacSensors/CPUFrequencyReader.swift) 动态载入 `libIOReport`。只订阅 `CPU Core Performance States`，按设备树的簇类型和 `reg` 低位编号匹配通道。以 `pmgr-child` 或 `pmgr` 的 `voltage-states*-sram` 读取频率表，区分 Hz 与 kHz。要求非空闲档位数量唯一匹配、V 索引顺序一致。可参考 [macmon 的 IOReport 采样实现](https://github.com/vladkens/macmon/blob/main/src/sources.rs)。
- [CoreClock](../MonitorKit/Sources/MonitorCore/CoreClock.swift) 计算 `Σ(档位 GHz × 该档驻留时间增量) / Σ非空闲驻留时间增量`。CPUI 按每核活跃时长再加权，得到分组和整机均频。共享频率域中的各核按各自活跃区间统计，读数为估算值。缺测不参与加权，零活跃时间显示空闲。非公开接口缺失时仍显示 Mach 负载。
- 仅 CPU 详情可见并在采样时持有订阅。沿用 `Sampler` 的串行队列和定时器，`Snapshot.clocks` 只保留最近一轮，不存入历史。暂停时释放订阅并冻结画面，恢复首帧重新建立基线。离开 CPU 详情或关闭弹窗会清除频率。1 分钟和 5 分钟窗口切换的是负载历史。

#### 进程 CPU 占用

[ProcessScanner](../MonitorKit/Sources/MacSensors/ProcessScanner.swift) 在独立 actor 内枚举可读进程。以相同 PID 和 `ri_proc_start_abstime` 匹配连续样本，丢弃退出、复用和计数倒退的进程。`100 × Δ(ri_user_time + ri_system_time) / Δmach_absolute_time` 使用同一 Mach 时基，单核满载为 100%。首次扫描建立基线，约 0.5 秒后再次扫描，随后每 5 秒刷新可读进程的前五名。内存排行首次扫描即可返回。CPU 与内存详情复用同一排行视图，切换时取消旧任务并清空行。

### 内存

`SystemSensors.memory()` 在同一轮采样中读取 `ProcessInfo.physicalMemory` 和 `host_statistics64(HOST_VM_INFO64)`。所有页数乘以 `getpagesize()` 返回的实际页长。菜单栏、分段圆环和历史使用同一份 `MemoryUsage`。显示时按 1024 进位。字段定义见 [XNU 的 vm_statistics64](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/mach/vm_statistics.h)。

| 指标 | 计算方法 |
| --- | --- |
| 应用内存 | 以 `max(0, internal_page_count − purgeable_count)` 估计不可回收的匿名页。与活动监视器的数字可能不同 |
| 联动内存 | `wire_count` 页 |
| 已压缩 | 压缩器实际占用的 `compressor_page_count` 页，压缩前的逻辑页不另计 |
| 已使用 / 可用 | 前三项合计为已使用，除以物理总量即使用率。总量减去已使用为可用估算，包含可回收的缓存 |
| 交换空间 | `vm.swapusage` 的 `xsu_used`，单列。查询失败显示「—」 |
| 内存压力 | `kern.memorystatus_vm_pressure_level` 的 [XNU 等级](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_memorystatus_notify.c#L1754-L1778)映射为正常、警告、严重。接口不可用或值无法识别时显示未知。与[内存使用率](https://support.apple.com/zh-cn/guide/activity-monitor/actmntr1004/mac)分开呈现 |

内存为瞬时值，首次采样与恢复首帧就能显示。折线按时间戳定位，指针选择相邻的实际样本。暂停、睡眠或计时异常后的首帧标记 `startsSegment`，跨段和缺测处断线，也不跨空档读取悬停值。

单击内存卡片或按 `M` 进入详情。`Controller` 启动 `ProcessScanner`，立即查询进程，此后每 5 秒刷新。`proc_listallpids` 枚举 PID，`proc_pid_rusage(RUSAGE_INFO_V2)` 按 `ri_phys_footprint` 降序取前五名，只为入榜者读取名称。显示 PID、占用及可读数 / 枚举数，条形长度相对榜首。进程口径与整机统计不同，不加总反推应用内存。自用版依赖 [libproc](https://github.com/apple-oss-distributions/xnu/blob/main/libsyscall/wrappers/libproc/libproc.h)，无权限或已经退出的进程会跳过。暂停、返回总览和关闭弹窗均取消刷新，丢弃迟到的结果。名单不进入历史或偏好。

### 网速

使用 `sysctl(CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0)`，从 [if_msghdr2](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/net/if.h) 读取 [if_data64](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/net/if_var.h) 的接收与发送累计字节。解析时检查长度、边界和对齐，接口列表增长时允许再取一次。系统查询失败只影响网络。无需网络请求、抓包或额外权限。

| 条件 | 行为 |
| --- | --- |
| 自动汇总 | 只统计 UP、RUNNING 且名字符合 `en[0-9]+` 的接口，避免同时累加物理网卡、网桥和隧道。该规则是本机适用的命名筛选，不能识别所有第三方虚拟网卡 |
| 指定接口 | 只统计所选 BSD 名称，可指定 `en*`、`utun*`、`ppp*`。接口暂时消失时显示未连接，不偷偷改到另一块网卡 |
| 正常差分 | 每个接口核对名称和索引，分别算接收、发送的 UInt64 增量。汇总后除以真实间隔。例如 2.5 秒下载 5,000,000 字节就是 2.0 MB/s |
| 网卡重置或新增 | 跳过该接口第一次差分，其余连续接口仍可更新。全部无效时显示「—」。改选统计范围会清空旧网络历史 |
| 暂停、睡眠或异常长间隔 | 清空差分基线。下一份计数只用于建立新基线，避免恢复时出现流量尖峰 |

#### 本次累计流量

[SessionTraffic](../MonitorKit/Sources/MonitorCore/Network.swift) 对每个接口用同一对 64 位计数同时计算速率和累计量。按 BSD 名称分开累计有效的原始字节增量，索引仅用于校验相邻两帧是否连续。`Snapshot.totals` 按所选范围汇总，包含本次启动以来该范围内已经断开的接口。首个有效区间之前返回 `nil`，有效但空闲时返回零。

切换接口只清除旧网络曲线，下一帧仍累计各自的字节，暂不展示跨切换的速率。重置基线、暂停、睡眠和 5 分钟历史淘汰都保留累计量。退出后随 `Monitor` 释放，不写入偏好。

#### 进程网速

单击网络卡片或按 `N` 进入详情。网卡选择按钮的命中优先级高于卡片，悬停图表仍读取对应历史列。进程排行和累计量都独立于历史窗口。自动模式区分应用发起传输的位置与物理网卡计数，手选模式严格使用指定接口。

- [NetworkProcessScanner](../MonitorKit/Sources/MacSensors/NetworkProcessScanner.swift) 动态解析 macOS 私有框架 `NetworkStatistics`，在采样队列订阅 TCP 和 UDP 的计数回调。接入方式参考 [NetworkStatistics 的逐进程统计说明](https://www.greatone.tech/blog/macos-per-process-network-stats/)，回调字段与执行队列已在本机核对。读取进程归属、接口、连接起始时刻和收发计数，不需要外部命令。
- [NetworkProcessRoute](../MonitorKit/Sources/MacSensors/NetworkProcessRoute.swift) 在自动模式的每次排行查询前，通过 [SystemConfiguration 全局网络配置](https://developer.apple.com/documentation/systemconfiguration/scdynamicstorekeycreatenetworkglobalentity%28_%3A_%3A_%3A%29) 同时读取 IPv4、IPv6 的主接口和系统代理。主接口中有活动的 `utun*` 或 `ppp*` 时，榜单只选这些主隧道，去掉物理网卡上重复的外层转发。其他情况下使用 `en*`。仅有闲置隧道不会切换统计范围。
- 启用了指向本机的 HTTP、HTTPS 或 SOCKS 代理时，额外匹配 `lo0` 上的代理端口。只保留客户端连接，用服务端连接识别转发进程，整轮结束时剔除它的上游流量。只读取回环地址字段中的端口，不保存地址或检查传输内容。手选网卡不执行代理匹配。接口或代理端口变化时清空榜单并重建进程基线，不影响网卡总量。
- 主隧道模式可能漏掉绕行的直连流量。系统没有将分流隧道列为主接口、代理使用独立转发进程、使用 PAC 或客户端自行设置代理时，可能无法还原实际应用。手选物理接口可以直接检查网卡上的进程。
- 首次查询建立基线，约 0.5 秒后再次查询，随后跟随主采样计时器。`NetworkProcessMeter` 用所选活动网卡的索引过滤连接。按来源标识、进程身份和连接起始时刻匹配前后读数，先差分再按 PID 与 `uniqueProcessID` 合并。仅能确认在本轮内新建的连接才从零开始。连接移除时释放基线，保留本轮已收到的增量，避免其他连接的流量被抵消。
- 以两次查询完成之间的实际秒数换算 B/s。若开页紧邻采样时刻，不足 0.25 秒的片段合入下一轮。按上传与下载合计速率降序取前五，同速时 PID 小的优先。网卡计数包括协议开销，进程统计可能遗漏短连接、无接口归属的流量或隧道内层数据。二者独立计算。
- 暂停、离页、切换接口和关闭弹窗释放旧订阅，恢复时重建基线。控制器通过 `generation` 丢弃迟到的查询结果。进程榜区分加载、接口不可用和没有活跃进程。私有框架或所需字段不可用时，网卡曲线与累计量照常更新。

## 调度与界面生命周期

| 状态 | 采样 | CPUI 和 AppKit |
| --- | --- | --- |
| 收起 | 自动模式每 3 秒 | 只更新状态项，不提交 CPUI 帧。30 秒未重开则释放离屏目标和图像 |
| 展开 | 自动模式每 1 秒 | 即时使用最近快照，后续采样或交互触发绘制。弹窗锚定到状态按钮 |
| 手动 | 可固定 1、2、5 秒 | 适用于收起和展开两种状态 |
| 低电量或严重发热 | 常规采样间隔至少 2 秒 | 不启用循环动画 |
| 暂停或系统睡眠 | 将计时器停到 `.distantFuture` | 暂停保留最后读数，睡眠关闭弹窗。唤醒不会覆盖手动暂停 |

`Controller` 将策略和 `Sampler.Detail` 一起交给采样队列。每次只启用一种附加采样，即 CPU 频率、网络排行或两者都关闭。CPU 和内存的进程扫描另由 `ProcessScanner` 执行。

- 启动或恢复时立即读取系统计数，先发布内存读数。`Sampler` 用同一个计时器在基线后约 300 ms 触发一次，按实际时间差计算首组 CPU 和网速，再转为常规周期。首轮允许 5 ms 调度余量，常规周期允许 75 ms。改周期时扣除距上次采样已过的时间。
- 进入 CPU 或网络详情时，分别在采样队列安排一次约 300 ms 或 500 ms 后的读取。频率随已有快照发布，网络排行单独回调。两者都不写入系统历史，也不重复累计网卡字节。主计时器在等候首读期间和首读后 250 ms 内仍更新常驻指标，跳过详情采样，避免短间隔覆盖读数。
- 切页、收起、暂停或睡眠时取消对应的一次性任务，释放订阅。仅当网卡名称集合变化时重排菜单列表。
- 同一网络范围内调整周期只更新回调，保留订阅和差分基线。每次查询捕获当时的回调，控制器按代次丢弃迟到的结果。切换网卡时 `Monitor.select` 清除旧网络曲线，保留各接口计数、累计量和 CPU、内存历史。
- 网络详情的快照和排行分两次到达。第一次更新安排 16 ms 后刷新。如果第二次更新在这之前到达，就立即用最新数据绘制一帧，取消原定的刷新。单独到达的结果仍能显示。菜单栏和指针事件直接处理，收起时取消待绘制的帧。

`NSWorkspace` 的[睡眠](https://developer.apple.com/documentation/appkit/nsworkspace/willsleepnotification)与[唤醒](https://developer.apple.com/documentation/appkit/nsworkspace/didwakenotification)通知负责系统休眠。时间差超过相邻两次计划周期中较长者的三倍时丢弃差分。这样，从 5 秒切换到 1 秒时，第一段有效的 5 秒数据仍可使用，之后按 1 秒周期判断。

全局设置只保存显示组合、内存和 CPU 样式、接口名、周期、历史窗口。应用使用 [LSUIElement](https://developer.apple.com/documentation/bundleresources/information-property-list/lsuielement) 隐藏 Dock 图标，右键菜单保留退出入口。应用不自动注册登录项。

## 菜单栏与弹窗布局

[菜单栏样张](assets/menu-styles.png)使用与应用相同的 2× 模板图。Core Text 对齐双行基线，网速区占 54 pt，可见指标之间留 5 pt，状态按钮左右共留 8 pt。系统按背景给模板着色。下表是请求给 AppKit 的按钮宽度，单位为 pt。

| CPU 样式 | 仅 CPU | 网速和 CPU | 含义 |
| --- | --- | --- | --- |
| 百分比 | 34 | 93 | 上排 CPU，下排整机使用率 |
| 负载条 | 34 | 93 | 上排 CPU，下排负载条 |
| 历史折线图 | 49 | 108 | 从左到右显示最近 12 次采样，采样间隔可变 |
| 逐核柱图 | 49（12 核） | 108（12 核） | 每个逻辑核心占一柱，柱高对应本次负载 |

百分比和横向负载条以双行显示，均无外框。历史折线图和逐核柱图共用高 20 pt 的圆角框，描边为 1 pt。历史折线按采样顺序等距排列，最新值在右侧，缺测时中断连线。沿用旧版历史样式的偏好值 2，逐核样式的偏好值仍为 3。

逐核柱图在 12 核设备上含边框宽 41 pt，与历史折线图等宽。柱区与描边内侧的上下左右留白均为 2 pt，满载柱高 14 pt。相邻柱间留 1 pt，每个逻辑核心独占一柱。新样本按 Mach 下标读取 `Load.cores`，不排序、不合并。缺测时沿用上一次的柱数，首次采样前由 `ProcessInfo.processorCount` 预留空间。逐核读数参与状态比较，整机平均值相同时，负载在核心之间迁移也会刷新图像。

`StatusDisplay.drawsSameImage` 只比较当前模式和样式实际绘制的字段。仅 CPU 时网速变化不会重绘图片，仅网速时也忽略 CPU 的变化。提示与辅助功能摘要独立比较，仍可报告隐藏指标的最新值。暂停图标只依赖暂停状态和宽度。

`DisplayMode` 用 1、2、4 三个位表示网速、CPU、内存，右键菜单至少保留一项。旧版单项偏好 1 和 2 沿用，原默认值 0 启用全部三项。内存百分比和横条宽 26 pt，小圆环宽 20 pt。仅内存时按钮宽 34 或 28 pt。显示网速、内存百分比和 CPU 时，默认宽 124 pt，切换到历史折线或 12 核柱图时宽 139 pt。

仅网速模式为 62 pt。样式变化时重新计算宽度，同一种样式下切换单位、暂停或等待采样均保持宽度。弹窗使用 AppKit 的有效外观，图表和控件的命中区域由 Rust 统一维护。

## AppKit 与 CPUI 的边界

[Panel.h](../ui/include/Panel.h) 定义固定宽度的 C 接口。Swift 在主线程独占不透明句柄，Rust 通过 [Context](https://docs.rs/cpui/0.4.3/cpui/struct.Context.html) 和 [Offscreen](https://docs.rs/cpui/0.4.3/cpui/struct.Offscreen.html) 驱动一帧，不再启动 winit 的事件循环。

### ABI 6 的输入约定

[PanelContent](../app/Presentation/PanelContent.swift) 按以下约定构造 `OMInput`。Swift 数组和字符串只在 `om_render` 期间借给 Rust。

| 字段 | 单位与状态 |
| --- | --- |
| `OMPoint` | 相对最新采样的秒数、CPU 与内存比例、上下行 B/s。读数为负表示缺测，`starts_segment` 标记新时间段 |
| `OMCore` | 负载比例、GHz、活跃时长和核心类型。频率为零表示空闲，负值表示缺测 |
| `OMMemory` | 字节数与压力等级。总量为零表示内存缺测 |
| `total_down`、`total_up` | 对应网络范围的累计字节。`has_totals` 区分缺测和实测零值 |
| `OMProcess` | 最多 5 行。`value` 在 CPU 页为单核百分比，内存页为字节数，网络页为下载 B/s。`upload` 仅在网络页使用，单位 B/s |
| `process_total`、`app_traffic` | 前者为 −1 表示加载，−2 表示暂不可用。后者标记主隧道或本机代理的应用侧计数 |
| `page`、`window_seconds`、`light` | 当前页面、60 或 300 秒的历史窗口、浅色外观标记 |

### 调用和像素所有权

| 函数 | 所有权与错误处理 |
| --- | --- |
| `om_create` | 校验 ABI 版本、`OMInput`、`OMPoint`、`OMFrame` 的大小和 1× 或 2× 倍率。内容区 368 × 580 pt。跨屏倍率变化时重建目标 |
| `om_render` | 同步复制 Swift 临时数组与 UTF-8 名称。Rust 拥有像素，返回宽高及改变标志。下一次可变调用前 Swift 必须完成复制 |
| `om_action` | 与绘图共用逻辑坐标，返回时间范围、暂停、网卡选择、网络、CPU 与内存页面切换、菜单或图表悬停区域。宿主处理原生菜单和快捷键 |
| `om_hover_changed` | 用上次绘制的状态判断悬停内容是否改变。与绘制共用图表列、内存样本和总览核心的定位逻辑，CPU 详情的动态分组保留逐点更新 |
| `om_destroy` | 主线程一次性释放句柄。失败后菜单栏和原生退出菜单仍然可用 |

像素按 `0xAARRGGBB` 读取，在本机小端序使用 sRGB、`byteOrder32Little` 和 `premultipliedFirst`。`PanelContent` 校验尺寸后用 `CFDataCreate` 复制一份像素交给 CGImage，避免 Core Animation 异步读取被下一帧改写的内存。画面未改变时复用旧图像。Rust 对可能展开的 panic 做边界保护。

## 后续指标

下表是下一阶段的设计，当前版本未接入这些采集路径。

| 指标 | 采集和计算 | 校验与降级 |
| --- | --- | --- |
| 磁盘 | Foundation 读取卷容量。IOKit 逐设备按 registry entry ID 保存读写累计字节，分别计算 Δbytes / Δseconds，再对选定的同层设备求和 | 设备新增或消失、回退、长暂停时重建对应基线。热插拔后重建设备清单。无驱动统计仍显示容量。设备总计与进程账面 I/O 不要求相等 |
| GPU | 从有效加速器读取驱动报告值，验证为有限数且处于 0–100，再除以 100 | 首次缺键隐藏功能。若多个加速器存在，按设备区分。不能简单求和或将缺失当作空闲 |

## 验收与实施顺序

1. 已完成 CPU 类型及活跃均频、网络速率与本次累计流量、内存、三个详情页的进程排行、1 分钟与 5 分钟历史、逐核显示和常驻菜单。验证记录见[测试文档](verification.md)。
2. 加入磁盘容量和双向读写曲线。覆盖外接盘热插拔与 APFS 共享空间。
3. 加入 GPU 实验卡，验证驱动缺键和独立停用。
4. 补齐多屏、自动隐藏菜单栏、全屏空间、详细 VoiceOver 控件映射及长期能耗回归。

**首轮性能目标，待完整长测。** [短时性能对照](verification.md#性能复测)用于定位重复工作。 Release 构建在同一台 Mac 上预热 1 分钟，再分别记录收起和展开各 10 分钟。收起时平均 CPU 低于单核的 0.5%，弹窗绘制次数为零。总览按秒更新时平均 CPU 低于单核的 2%，绘制与复制 P95 低于 4 ms，热启动点击到可见 P95 低于 100 ms。记录物理占用、唤醒次数和 Energy Impact，检查 100 次开合后缓冲和 Mach 资源是否持续增长。首版用 Instruments 与自身计数器分开测量采集、计算、绘制和呈现。
