# PowerTrack

macOS 原生菜单栏电池使用统计工具。使用 Swift / AppKit / SwiftUI / IOKit / SQLite 编写，无第三方依赖、零联网、ad-hoc 签名，抗系统日志清理。

## 统计口径

按供电来源自动分段，**电池段与插电段分别统计、互不混算**：

- **电池段**：拔电（AC → BATT）到插电（BATT → AC）；**插电段**：插电到下一次拔电。
- **使用时间**：该段的自然经过时间，包含熄屏与睡眠，不按用户活跃度统计。
- **亮屏时间**：由 `pmset -g log` 中 `Display is turned on` / `Display is turned off` 事件配对累计，缺口不跨配对、近邻去重。
- **插电时冻结**：插上电后上一电池段数字停住不再增长，插电段实时累计；拔电后开始新的电池段。
- **周期**：仅保留最近 **7 个电池段（充放电周期）** 及夹在其中的插电段，当前段不删除。
- 支持 100% 满电拔电，也支持任意电量中途拔电（AC → BATT 间隔 ≤ 60 秒）；兼容升级前只有断电事件的旧本地库。

## 为什么清理系统日志不影响

macOS 电源事件原始日志位于 `/var/log/powermanagement/*.asl`，部分清理工具（如腾讯 Lemon）会删除该目录。PowerTrack 不依赖这份日志长期存活：

1. 通过 IOKit / IOPS 实时通知感知供电状态变化，2 秒轻量读取屏幕状态；
2. 状态跳变时立刻读取 `pmset -g log` 校准原始事件时间戳；
3. 每 2 分钟做一次校对，首次启动导入可用历史；
4. 所有事件落盘到 `~/Library/Application Support/PowerTrack/events.sqlite`（WAL 模式、`INSERT OR IGNORE` 去重），统计来自本地库。

即使日志被清空，程序仍在运行并持续记录后续状态；关机/睡眠期间不会有采样，恢复后不会用采样时刻伪造原始时间。

### 低负载与防积压

- 单飞锁 + 15 秒超时，避免并发重入与请求风暴；
- 主线程 AppKit 刷新，dirty 合并写入 SQLite；
- 增量解析日志、失败不重试风暴、7 周期滚动清理。

## 菜单栏显示

在设置窗口或菜单栏右键菜单中勾选显示字段：

| 字段 | 说明 |
| --- | --- |
| 使用时间 | 断电后自然经过 |
| 亮屏时间 | Display on/off 配对累计 |
| 电量 | 当前电池百分比 |
| 周期序号 | 当前是第几个周期 |
| 断电时刻 | 本周期开始时间 |
| 插电使用 | 当前（或最近一次）插电段的自然经过 |
| 插电亮屏 | 当前（或最近一次）插电段的亮屏累计 |

分隔符可选 ` · `、` | `、空格。全部取消勾选时显示黑白海獭模板图标（浅色菜单栏为黑色、深色菜单栏自动反白），确保应用始终可唤回。偏好变更后即时生效，时间读数每秒刷新。

详情弹窗顶部显示「上次充电时刻 · 充至电量」与「断电时刻 · 当前电量」，下方分组列出最近 7 个电池周期与插电时段；与设置窗口互斥显示，点击外部自动收起。支持「登录时启动」。

## 编译

需要 macOS 与 Xcode Command Line Tools：

```bash
./build.sh
```

脚本会编译 `PowerTrack` 与 `powertrack-cli`，生成 `PowerTrack.app`（ad-hoc 签名）和 `PowerTrack.dmg`。

命令行工具位于 `PowerTrack.app/Contents/MacOS/powertrack-cli`，直接读取本地 SQLite 库输出统计，不依赖电源日志。

## 目录结构

```
Sources/          Swift 源码（App / Engine / Collector / Store / Models / CLI）
Resources/        应用图标 AppIcon.icns 与菜单栏黑白模板图
build.sh          编译与打包脚本
Info.plist        应用信息
LICENSE           MIT 许可证
```

## 许可

[MIT](LICENSE) © 2026 LYSumuze
