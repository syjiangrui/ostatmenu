# oStatMenu 0.1.4 架构与文档评审

2026-12-31 · macOS 个人自用版 · [使用说明](../README.md) · [现有架构](architecture.md) · [验证记录](verification.md)

> **后续进展**　0.1.5 已完成下列三项重构，详见[重构回归](verification.md#重构回归)。下文保留评审时的观察和建议，行号对应 [0.1.4 源码快照](https://github.com/syjiangrui/ostatmenu/tree/1785b0356b129d2fb78fd8639076cfca22eaa4ad)。

**建议在接入内存和磁盘前做一次局部重构。** 先统一图表读数，再收拢采样配置的变更逻辑。这两处已经影响用户看到的数据。保留单进程、AppKit 宿主、串行采样和 Rust CPUI 绘图。第三项优化可以独立安排。

## 1. 柱高与悬停读数不一致 · 优先修复

[dashboard.rs](https://github.com/syjiangrui/ostatmenu/blob/1785b0356b129d2fb78fd8639076cfca22eaa4ad/ui/src/dashboard.rs#L155-L171) 第 155–171 行按样本覆盖的时间给每列加权，[第 232–243 行](https://github.com/syjiangrui/ostatmenu/blob/1785b0356b129d2fb78fd8639076cfca22eaa4ad/ui/src/dashboard.rs#L232-L243)却按距离查找最近的原始采样点。一个采样点记录的是截至该时刻的一段时间。鼠标靠近这段时间的起点时，会选到前一段的值。

| 临时测试输入 | 柱子表示的值 | 悬停返回的值 |
| --- | --- | --- |
| 1 分钟窗口，每 3 秒采样。前一段为 10%，最近 3 秒为 90%，指向 2.5 秒前 | CPU 90% | CPU 10% |
| 同一时间位置，下载速率从 100 升到 900 B/s | 900 B/s | 100 B/s |
| 5 分钟窗口，每秒采样。此前 CPU 为 10%，最后 1 秒为 100%，指向最新一列中间 | 加权均值约 32.8% | CPU 10% |

**修改建议**　让鼠标横坐标直接选中绘图使用的同一列，读数、时间范围和竖向标记都取自这一列。移出图表后恢复最新原始读数。空列显示缺测，避免跨越空档查找相邻值。这样可以删掉当前基于刷新间隔的距离容差。若刷新间隔不再参与绘图，等下一次必要的 ABI 更新时再移除该字段。

**验收**　上述三例的提示值与柱高一致。另测时间轴两端、采样间隔变化和暂停留下的空档。现有 Rust 测试只校验列均值和命中区域，没有比对同一位置的绘图与读数。

## 2. 配置变化误清空采样基线 · 优先修复

[菜单动作](https://github.com/syjiangrui/ostatmenu/blob/1785b0356b129d2fb78fd8639076cfca22eaa4ad/app/MenuBar/Menus.swift#L86-L96)第 86–96 行调用 [Controller.applyPolicy](https://github.com/syjiangrui/ostatmenu/blob/1785b0356b129d2fb78fd8639076cfca22eaa4ad/app/App/Controller.swift#L100-L105) 第 100–105 行。控制器先清空展示快照，随后 [Sampler.configure](https://github.com/syjiangrui/ostatmenu/blob/1785b0356b129d2fb78fd8639076cfca22eaa4ad/MonitorKit/Sources/MacSensors/Sampler.swift#L17-L23) 第 17–23 行取消计时器并同时重置 CPU 和网络基线。[Monitor.record](https://github.com/syjiangrui/ostatmenu/blob/1785b0356b129d2fb78fd8639076cfca22eaa4ad/MonitorKit/Sources/MonitorCore/Samples.swift#L118-L129) 已能单独处理网卡切换，外层重置让这个区分失效。

临时测试直接运行了实际的采样器和系统计数读取。切换网卡后历史中原有 CPU 值还在，但新样本的 CPU 为空，约 1.03 秒后恢复。重复应用相同配置也会让两项读数都缺失。把周期从 1 秒改为 5 秒，两项读数约 5.07 秒后才重新有效。另从代码看到，暂停时选网卡会把冻结的 CPU 快照一起清空。

**修改建议**　让采样队列统一判断新旧配置的差异。控制器只提交用户意图和展示结果。复用现有计时器及 `Monitor` 的差分逻辑。

| 变化 | 应有行为 |
| --- | --- |
| 重选相同选项 | 不重启计时器，不插入空样本 |
| 刷新周期、展开状态或节能策略变化 | 只调整下一次触发时间，按真实间隔差分。缩短周期时，不能用新的短周期判定上一个正常长周期失效 |
| 切换网卡 | 仅清空旧网络数据，保留 CPU 的当前值、历史和基线。暂停期间亦保留 CPU 快照 |
| 暂停、睡眠及恢复 | 停止时冻结展示，恢复后重建两组基线，防止跨长间隔计算 |

**验收**　补测从采样器配置到发布快照的完整路径。[现有网卡切换测试](https://github.com/syjiangrui/ostatmenu/blob/1785b0356b129d2fb78fd8639076cfca22eaa4ad/MonitorKit/Tests/MonitorCoreTests/MonitorTests.swift#L55)直接调用 `Monitor.record`，绕过了触发问题的外层重置。保留旧代次快照过滤，确认重排计时器后下一帧仍能送达。

## 3. 隐藏指标也会触发菜单栏绘图 · 可后置

[StatusDisplay](https://github.com/syjiangrui/ostatmenu/blob/1785b0356b129d2fb78fd8639076cfca22eaa4ad/app/MenuBar/StatusDisplay.swift#L78) 的自动相等比较包含 CPU 与上下行字段。[Controller.update](https://github.com/syjiangrui/ostatmenu/blob/1785b0356b129d2fb78fd8639076cfca22eaa4ad/app/App/Controller.swift#L149-L159) 第 149–159 行用同一个判断更新图片、提示和辅助功能文本。

在「仅 CPU」下只改变网速，在「仅网速」下只改变 CPU，两次比较均判定对象不同，但实际生成的位图逐字节相同。提示文本确实变了。建议将图像更新条件与文字更新条件分开，按当前样式比较参与绘制的字段。无需增加图片缓存或轮询。未测得这项改动能节省多少电量。

## 文档核对

| 位置 | 建议 |
| --- | --- |
| [使用说明](https://github.com/syjiangrui/ostatmenu/blob/1785b0356b129d2fb78fd8639076cfca22eaa4ad/README.md#L30-L51)第 30、32、51 行 | 明确悬停展示的是该列时间段的均值。把暂停期间切换网卡仍保留 CPU 列为验收条件，修复后再写成已支持行为 |
| [架构说明](https://github.com/syjiangrui/ostatmenu/blob/1785b0356b129d2fb78fd8639076cfca22eaa4ad/docs/architecture.md#L27-L30)第 27–30 行 | `Snapshot.interfaces` 是可选接口列表，实际选中范围在 `SamplingPolicy.scope`。菜单栏也使用负值表示缺测。当前图像刷新依赖整个展示对象是否改变 |
| [验证记录](https://github.com/syjiangrui/ostatmenu/blob/1785b0356b129d2fb78fd8639076cfca22eaa4ad/docs/verification.md)与[可行性报告](https://github.com/syjiangrui/ostatmenu/blob/1785b0356b129d2fb78fd8639076cfca22eaa4ad/docs/feasibility.md) | 保留历史版本与实验边界。原型的绘图耗时和旧版本的 62 秒短测无法证明当前版本的十分钟能耗目标。补充上述跨模块回归后再更新验证结论 |

## 重构边界

- 保留系统返回缓冲区的长度检查、Mach 资源释放、计数器回退处理、跨线程代次校验和 C 接口的内存与生命周期约束。Swift 在 Rust 下一次渲染前复制像素是必要的所有权转换。
- 优先删掉重复的状态决策和独立的悬停算法。不要在菜单、控制器和采样器各加一套条件去修复同一现象。暂缓通用插件协议、额外进程、事件总线以及零拷贝改造。
- 当前 301 份历史上限和单写入者模型足以支撑已有功能。等新增指标确实需要独立频率或实测出现阻塞，再拆慢查询队列。

## 本次验证范围

在独立源码副本中离线运行 [测试脚本](https://github.com/syjiangrui/ostatmenu/blob/1785b0356b129d2fb78fd8639076cfca22eaa4ad/scripts/test.sh)，全新 Release 构建及 8 项采样、7 项菜单栏、4 项 Rust 测试通过。另用临时测试复现上述三项，分别使用合成图表输入、真实采样计时器和位图字节比较。仅修改 Rust 文本的增量构建也已验证能重新链接。原项目的 48 处本地文档链接与锚点、Swift 格式、架构图 XML、应用配置和签名检查通过。

本次未重跑桌面弹窗冒烟测试、实际合盖、多屏或长期能耗测试。临时测试未并入正式测试集。评审没有改动应用代码、构建产物或用户偏好。
