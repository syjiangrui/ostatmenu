# 复测 AppKit 与 CPUI 的集成

这是[可行性调研](../../docs/feasibility.md)使用的独立原型。[常驻应用的构建和测试](../../README.md#开发和验证)使用仓库根目录下的 `scripts/`。原型有自己的 Cargo 包、C 接口和固定画布。

本程序一次运行后退出，不安装应用、登录项或后台服务。它用本机数据验证 [oStatMenu 设计](../../docs/architecture.md)中的关键接口。程序收集约 8 秒 CPU 样本，读取内存、磁盘和可选 GPU 字段，统计可读进程数量，再渲染两个倍率的 CPUI 图表。

## 运行

需要 macOS、完整 Xcode 或提供对应 SDK 的命令行工具、Rust 和 Cargo。已在 Apple Silicon、Xcode 27.3 和 Rust 1.99.1 上验证。首次构建需要下载 Cargo.lock 锁定的依赖。以普通用户身份从项目根目录运行。

```sh
# 采样、渲染、注入两次点击并输出计时
./spikes/macos/run.sh

# 另在当前图形会话创建临时菜单栏按钮，自动点开再关闭弹窗
./spikes/macos/run.sh --popover
```

运行脚本会更新本目录下的 `output/probe`、`output/panel@1x.png` 和 `output/panel@2x.png`。构建缓存默认位于 `target/`，也可设置绝对路径 `CARGO_TARGET_DIR`。以上两个目录均不纳入源码。

## 读懂输出

- `samples=32` 表示得到了 32 组差分。最后一组 `Reading` 中 CPU 以百分数表示，磁盘吞吐单位为十进制 MB/s。GPU、容量和吞吐的负值表示探针没有数据，图表会隐藏对应数值或显示「—」。
- `readable` 统计本轮可读的进程，`denied` 统计权限拒绝，`other` 包含扫描过程中退出等情况。程序不会输出进程名、PID、命令行或路径。
- `self CPU` 比较进程时钟和经过时基换算的 CPU 计数。用它检查单位，两个时间点并非同时读取，允许少量误差。
- 两行 `input=ok` 分别表示 1×、2× 输入断言通过。程序在宿主内模拟按下和释放，检查 CPU 图能切换到系统态并切回。每个倍率轮转样本 200 帧，测量渲染与生成 CGImage 的同步时间。
- 仅在追加 `--popover` 时检查 `shown=true closed=true`。程序向自己的状态按钮发送两次 `performClick`，检查弹窗与内容窗口的状态后退出。运行期间请让该按钮有可用的菜单栏空间。

[留档输出](baseline.txt)与[图表样本](../../docs/assets/panel@2x.png)来自同一次运行。此处不测后台常驻开销，也没有模拟系统睡眠。进程权限与驱动字段的可用性会随系统和负载改变。

## 源码

| 文件 | 作用 |
| --- | --- |
| [Metrics.swift](Metrics.swift) | Mach、Foundation、IOKit 与 libproc 的短时采样 |
| [Host.swift](Host.swift) | Swift 宿主、CGImage、输入断言、计时与可选状态项检查 |
| [Bridge.h](Bridge.h) | 试验用 C 接口，约定像素及数据的生命周期 |
| [src/lib.rs](src/lib.rs) | CPUI Context、Offscreen、柱图、环图和交互 |
| [run.sh](run.sh) | 构建 release 静态库并链接 Swift 可执行文件 |

验证程序专门使用固定 32 个样本、固定画布和同步启动采集，核心断言失败会终止测试。正式应用的[弹窗宿主与绘图接口](../../docs/architecture.md#appkit-与-cpui-的边界)使用单独的 ABI，正式版的性能数据见[验证记录](../../docs/verification.md#资源占用的读法)。
