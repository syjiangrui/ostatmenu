# 用 CPUI 做 macOS 菜单栏资源监控是否可行

**阶段 0 原型验证已完成。** 当时用普通用户权限读取 CPU、内存和磁盘，生成 CPUI 图表并打开原生菜单栏弹窗。本文保留当时的数据、限制和选型建议。

> **后续实现**　[常驻版](../README.md)已支持网速、CPU、内存、逐核类型和可读进程排行。早期 `powermetrics` 探针在普通权限下受限。后续通过 IOReport 验证了 CPU 活跃均频估算，详见[频率采样](architecture.md#核心类型和频率)和[本机验证](verification.md#cpu-详情)。磁盘和 GPU 仍停留在原型阶段。

2026-12-30 · 本机验证 · [工程设计](architecture.md) · [复测方法](../spikes/macos/README.md)

<img src="assets/panel@2x.png" width="360" alt="CPUI 用本机实测数据绘制的 CPU 堆叠柱图、GPU 环图、内存和磁盘卡片">

上图是 CPUI 输出的 **360 × 354 点内容区**。它使用约 8 秒的真实样本，展示一次采集结果。菜单栏、弹窗边框与箭头由 AppKit 提供，未包含在这张图中。

## 阶段 0 的可行性判断

| 信息 | 原型证据与限制 | 当时的首版建议 |
| --- | --- | --- |
| CPU 总占用、用户态和系统态 | 实测成功。Mach 返回每个逻辑核的四类累计 tick。[XNU 定义](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/mach/processor_info.h) | 首次先取基线，之后画堆叠历史。总占用归一到 0–100% |
| 逐核环图与分组 | 实测 12 个逻辑核。本机有 Super × 2、Performance × 4、Efficiency × 6 三档。[Apple 的性能级查询](https://developer.apple.com/documentation/kernel/1387446-sysctlbyname/determining_system_capabilities)能查数量，无法单凭数量推导各 Mach 下标的归属 | 按逻辑核编号画环，另列拓扑。未证实映射时不把某一核标为 P 核或 E 核 |
| 内存及压力 | 实测读取联动页与压缩器占用页，页长 16 KiB。[XNU 的 VM 字段](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/mach/vm_statistics.h)与[系统内存压力](https://support.apple.com/zh-cn/guide/activity-monitor/actmntr1004/mac)含义不同 | 展示物理总量、联动、压缩。接入[压力事件](https://developer.apple.com/documentation/dispatch/dispatchsourcememorypressure)后显示等级，首个事件前显示未知。暂缓 App 内存拆分及压力百分比 |
| 卷容量、磁盘读写 | 实测根卷[可用容量](https://developer.apple.com/documentation/foundation/urlresourcevalues/volumeavailablecapacity)和一个块设备驱动的[读写累计字节](https://github.com/apple-oss-distributions/IOStorageFamily/blob/main/IOBlockStorageDriver.h) | 分开标注启动卷容量与设备合计吞吐。多个 APFS 卷可能共享空间，不能相加或把设备速率归到某个卷 |
| 进程排行 | [留档测试](../spikes/macos/baseline.txt)枚举到 729 个 PID，441 个可读，288 个被拒。苹果在 [libproc.h](https://github.com/apple-oss-distributions/xnu/blob/main/libsyscall/wrappers/libproc/libproc.h) 标明接口属于私有接口，[内核实现](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/proc_info.c)有权限检查 | 自用版可选，只列可读进程并说明覆盖范围。先做 CPU 和内存，磁盘排行等独立核对后再加 |
| GPU 利用率 | 本机通过 IOKit 从 `IOAccelerator → PerformanceStatistics → Device Utilization %` 读到 0–100 范围的数值。该驱动字段缺少跨机器、跨版本保证，读数准确度仍待校准 | 可选实验卡片。发现有效字段才出现，异常时单独停用。保留 CPU 面板 |
| GPU 显存、全系统 FPS | [Metal 计数器](https://developer.apple.com/documentation/metal/gpu-counters-and-counter-sample-buffers)适用于具体工作负载的采样。单个应用的分配量、屏幕刷新率均不能代表整机 GPU 内存占用或系统 FPS | 暂缓，不填推测值 |
| CPU / GPU 温度、实时 GHz、功耗和风扇 | 本机普通权限调用 `powermetrics` 被拒，原型阶段未验证其他读取路径。[thermalState](https://developer.apple.com/documentation/foundation/processinfo/thermalstate-swift.property)只说明系统热状态 | 可显示系统热状态文字。摄氏度、实时频率和瓦数暂缓，不随应用安装高权限服务 |
| 天气 | 属于独立联网功能。[WeatherKit](https://developer.apple.com/weatherkit/) 涉及开发者会员、天气数据服务和来源标注 | 资源监控首版保持离线。后续若需要天气，可先支持手动城市，单独决策数据源 |

## CPUI 适合负责哪一层

核对了 [CPUI v0.4.3](https://github.com/DEEIX-AI/cpui/tree/v0.4.3) 的发布源码，提交为 `1ae45c625a4f63c00e7c4814a406711393dda7bc`。验证程序使用 crates.io 的 `cpui = "=0.4.3"` 和锁文件。上游[支持表](https://github.com/DEEIX-AI/cpui/blob/v0.4.3/docs/zh-CN/roadmap.md)列出的 macOS 下限为 13，[许可证](https://github.com/DEEIX-AI/cpui/blob/v0.4.3/LICENSE)为 Apache-2.0。若将来分发，保留许可证和 [NOTICE](https://github.com/DEEIX-AI/cpui/blob/v0.4.3/NOTICE)，再审查其他依赖。

| 方案 | 菜单栏与弹窗 | 集成成本 | 选择 |
| --- | --- | --- | --- |
| 直接用 CPUI 和 `cpui-desktop` | [后台模式](https://docs.rs/cpui/0.4.3/cpui/fn.run_in_background.html)可常驻，[Tray](https://github.com/DEEIX-AI/cpui/blob/v0.4.3/crates/cpui-desktop/src/tray.rs#L119-L246)可换位图、设提示与菜单、接收事件。可以把数字画进位图。公开 API 没有原生按钮锚点或标题设置 | 最低，常规窗口自带事件和无障碍接入。要精确贴住状态项，还要另行取得锚点 | 如果接受“托盘图标 + 独立窗口”，这是后备路径 |
| **Swift AppKit 宿主 + Rust CPUI** | 自己持有 [NSStatusItem](https://developer.apple.com/documentation/appkit/nsstatusitem)，将 [NSPopover](https://developer.apple.com/documentation/appkit/nspopover) 锚定到其按钮，内容由 [CPUI Offscreen](https://docs.rs/cpui/0.4.3/cpui/struct.Offscreen.html) 绘制 | 需要 C ABI、输入转发、像素复制和辅助功能适配。本机已打通主要路径 | **主方案**，菜单栏文本、焦点、弹窗定位都由原生宿主管理 |
| Rust 通过 objc2 直接管理 AppKit | 同样能使用原生状态项与弹窗，[上游 macOS 实现](https://github.com/DEEIX-AI/cpui/blob/v0.4.3/crates/cpui-desktop/src/tray/platform/macos.rs)可供参考 | 少一套语言边界，需自行处理 Objective-C 对象、委托、线程约束及更多 unsafe 代码 | 若今后强要求全 Rust，再评估维护成本 |

关键差别在于**能否直接拿到菜单栏按钮来定位弹窗**。macOS 上，给 Tray 绑定非空菜单后，点击会由系统菜单处理。若没有菜单，能收到点击，但没有锚点。[CPUI 桌面集成说明](https://github.com/DEEIX-AI/cpui/blob/v0.4.3/docs/zh-CN/desktop.md#点击会做什么)与源码吻合。主方案不需要修改 CPUI，也不需要并行启动两个事件循环。

## 本机验证记录

环境为 macOS 27.3.1、arm64、32 GiB 内存、macOS SDK 27.3、Swift 6.4.4、Rust 1.99.1。仅在这台机器上运行，编译时部署目标为 macOS 13。采用普通用户权限，未启用 App Sandbox。

| 验证项 | 结果 | 能说明什么 |
| --- | --- | --- |
| 采样 | 32 次 CPU 差分，间隔约 250 ms。最后一次用户态 6.58%、系统态 3.95%，GPU 报告 51% | 数据能进入图表。磁盘速率取整段均值，内存和 GPU 取末次瞬时值 |
| 进程 CPU 单位 | 本进程 CPU 时钟 37.925 ms，累计计数差 910,247，经本机时基 125/3 换算约 37.927 ms | 当前机器的时间单位转换与独立时钟吻合。时基须运行时查询 |
| 1×，360 × 354 像素 | 中位 0.049 ms，P95 为 0.083 ms | CPUI 生成内容、复制像素、创建图像并提交给层的同步耗时 |
| 2×，720 × 708 像素 | 中位 0.166 ms，P95 为 0.323 ms | 相同测试，每帧像素约 1.94 MiB。当前尺寸应先保留一次安全复制 |
| 交互与弹窗 | 两种倍率均通过按下和释放切换图表的断言。状态按钮程序化点击后，`isShown` 变为真，再次点击后为假 | 已验证输入注入、真实状态项和弹窗开合。仍需验证真实鼠标、键盘、外部点击、跨屏与 VoiceOver |

性能数字来自一次 release 运行，每个倍率预热后轮转样本 200 次，取第 100 和第 190 个有序值。测试未计入采样、首次加载字体、显示合成、屏幕刷新等待或连续常驻能耗。[验证源码](../spikes/macos/Host.swift)可复测。不同负载下进程数量、读数和耗时都会变化。

## 原型阶段的验收目标

主路径已经通过可行性验证。当时的首版目标为 **CPU 菜单栏数字 → 实时历史图 → 关闭弹窗仍采样但停止绘制**。通过[验收条件](architecture.md#验收与实施顺序)后再扩展其他面板。若待机功耗超预算，先检查隐藏重绘、定时器唤醒和进程遍历，再决定是否优化像素复制。
