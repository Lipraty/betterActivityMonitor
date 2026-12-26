# Better Activity Monitor

[English](README.md)

一款用 Swift 和 AppKit 编写的 macOS 原生系统监视器。页面组织受 Windows 任务管理器启发；数据采集和系统操作使用 macOS 的 Mach、libproc、IOKit、SystemConfiguration 和 launchd 接口。

## 构建和运行

需要 macOS 26 或更高版本、Swift 6.2+ 和 macOS 26 或更新版 SDK。安装 Xcode 或 Command Line Tools 即可，无需第三方包或其他仓库。

```sh
./scripts/build.sh test
./scripts/build.sh
open "dist/Better Activity Monitor.app"
```

开发时可用 Xcode 打开 `Package.swift`。`./scripts/build.sh` 会生成应用图标并打包，产物仅供本地使用，采用临时签名，未经公证。

以下命令可在不读写个人历史记录的情况下，测量采样耗时和命令行进程的内存占用：

```sh
"dist/Better Activity Monitor.app/Contents/MacOS/BetterActivityMonitor" --benchmark 100
```

## 使用

- **进程、用户、详细信息**：按应用、用户或单个进程查看资源占用。按住 Control 可暂时冻结列表，便于选取目标。执行进程操作前会再次验证进程身份。
- **性能**：查看 CPU、内存、磁盘、网络和 GPU 的 60 秒曲线。搜索也能找到已折叠的网卡。不可用的指标显示 `—` 和原因，磁盘与网络显示实测速率。
- **应用历史记录**：累计实际观测到的 CPU 时间和磁盘读写量。**启动应用**列出 LaunchAgents，不等于所有登录项。**服务**展示 launchd 作业。
- **设置**：调整外观、语言、刷新速度和后台记录。可搜索收起的设置和菜单选项。

`⌃⌘S` 切换侧栏，`⌘1`–`⌘8` 切换页面，`⌘F` 搜索当前页，`Esc` 清空搜索，`⌘P` 暂停或继续，`⌘R` 手动刷新一次。

## 能耗与本地数据

默认每秒采样一次。低电量模式下，两次自动采样至少间隔 4 秒。窗口最小化、隐藏或完全被遮挡时停止自动采样；也可选择在后台每 5 秒记录一次。暂停时始终停止定时器，未观测的时段不补算用量。

用量历史保存在 `~/Library/Application Support/BetterActivityMonitor/app_history.db`，每分钟及正常退出时写入。独立版会一次性导入原生预览版的设置，并沿用原有数据库。可在「设置 → 诊断与数据」中清除本地历史记录。

[MIT 许可证](LICENSE)
