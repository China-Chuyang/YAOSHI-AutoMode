# YAOSHI Auto Mode

机械革命耀世笔记本的本地游戏进程检测与性能模式自动切换工具。它通过机械革命控制中心的本机 GCUBridge 通信服务切换办公、均衡、狂暴模式，并提供 Windows 系统托盘菜单和本地游戏库扫描。

> **项目状态：实验性、机型/控制中心版本限定。** 当前经过实际用户验证的环境为 MECHREVO YAOSHI，主板标识 `YAOSHI-JIGUANG-KUANGSHI Series-M6RP55xx`、Intel Core i9-14900HX、NVIDIA GeForce RTX 5070 Laptop GPU、机械革命控制中心 Service 5.56.60.10、GCUBridge 1.0.1.10、Windows PowerShell 5.1。其他机型和控制中心版本尚未验证。

## 功能

- 通过本机 MQTT 服务读取当前 OperatingMode 并切换模式。
- 模式映射（在上述验证环境中经抓包和实际操作确认）：
  - `office` → `OPERATING_OFFICE_MODE`，`OperatingMode=0`
  - `balanced` → `OPERATING_GAMING_MODE`，`OperatingMode=1`
  - `turbo` → `OPERATING_TURBO_MODE`，`OperatingMode=2`
- 进程白名单监控：第一个受管游戏启动时保存原模式并切到狂暴；所有受管游戏退出后恢复原模式。
- `runtime-state.json` 保存恢复状态，避免后台重启后丢失待恢复模式。
- 原生 Windows 系统托盘程序：无控制台窗口/任务栏按钮，可扫描并勾选要加入自动检测的应用程序、暂停/恢复自动模式切换、手动切换模式、打开配置和日志。
- 游戏库扫描：Steam app manifests、Epic `.item` manifests、常见固定盘游戏目录和用户配置的 `SearchRoots`。
- 扫描时按进程名去重并保留已存在游戏的 `Enabled` 状态。
- 扫描后后台监控进程会检测 `games.json` 修改并热加载名单。

## 安全与限制

- 通过 `127.0.0.1:13688` 连接本机 GCUBridge；项目不会主动访问外部服务器。
- 公开源码不包含厂商 MQTT 凭据，也不包含从 `GCUBridge.exe` 提取认证信息的实现。首次连接前，用户必须自行配置设备本地的 `private\\Get-MqttIdentity.ps1` 提供程序；该目录已加入 `.gitignore`，严禁提交或分享。具体接口见 `docs/MQTT-AUTH-PROVIDER.md`。用户名、密码不得写入配置或日志。
- 绝不写 EC 寄存器、BIOS 变量或控制中心配置文件。性能模式通过 GCUBridge 的 `Fan/Control` 消息请求，由官方控制中心服务处理。
- GCUBridge 在部分安装中会监听 `0.0.0.0:13688`；请勿配置路由器端口转发或主动将该端口暴露到局域网/公网。按需使用 Windows 防火墙限制非本机访问。
- 不要公开原始 `.pcap` / `.pcapng` 抓包、GCUBridge/GCUService/ACPIDriverDll 等厂商二进制、个人 `games.json`、日志、`runtime-state.json` 或设备序列号。
- 游戏 EXE 自动识别基于文件元数据、文件大小和目录启发式，不保证始终选中真正的主游戏进程。首次扫描默认把新发现项目添加为禁用状态；检查 `ProcessName` 后再把 `Enabled` 改为 `true`。
- 不会直接监控 NVIDIA 的通知弹窗；通过游戏进程识别同一触发条件。
- 与 MECHREVO/机械革命、NVIDIA 均无隶属或官方认可关系。厂商可能随控制中心更新变更内部 MQTT 协议/认证方式。

## 系统要求

- Windows 10/11 x64（Windows PowerShell 5.1）。
- .NET Framework 4.x C# 编译器（`csc.exe`，Windows 系统通常自带）。
- 已安装并运行机械革命控制中心及 `GCUBridge` 服务。
- 对应机型的控制中心 GCUBridge 版本兼容性。

## 安装

1. 下载源码 ZIP 或克隆仓库。
2. 退出受管游戏，并等待任何 `runtime-state.json` 恢复状态消失。
3. 进入 `installer` 文件夹，双击 `Install.bat`。
4. 安装器会使用当前系统同一 Framework 目录中的 `csc.exe` 和 DLL 编译原生托盘程序，复制运行脚本到 `%LOCALAPPDATA%\YAOSHI-AutoMode`，注册当前用户登录任务并启动。
5. 首次安装时从 `config/games.example.json` 创建 `games.json`。更新时会保留已有的 `games.json` 和日志。
6. 右键通知区域 YAOSHI 图标，使用“扫描并选择要添加的应用程序”勾选需要监控的游戏，或点击“停止程序（暂停自动切换）”暂停自动切换。暂停时后台会先尝试恢复游戏前性能模式；再次点击可恢复自动切换。

安装目录：

```text
%LOCALAPPDATA%\YAOSHI-AutoMode
```

## MQTT 本机身份提供程序（必读）

公开版本有意省略设备特定的 MQTT 认证提取实现，以免将可能被多个设备共用的本机服务凭据公开。模式切换命令在没有本机身份提供程序时会安全失败，不会发送控制命令。请阅读 [MQTT-AUTH-PROVIDER.md](docs/MQTT-AUTH-PROVIDER.md)。不要将该文件或任何凭据提交到 GitHub。

## 手动模式切换

打开 PowerShell：

```powershell
$dir = "$env:LOCALAPPDATA\YAOSHI-AutoMode"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$dir\YAOSHI-AutoMode.ps1" -Mode status
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$dir\YAOSHI-AutoMode.ps1" -Mode office
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$dir\YAOSHI-AutoMode.ps1" -Mode balanced
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$dir\YAOSHI-AutoMode.ps1" -Mode turbo
```

## 游戏名单与自动发现

配置文件：`%LOCALAPPDATA%\YAOSHI-AutoMode\games.json`。模板见 `config/games.example.json`。

- `PollSeconds`：游戏进程检测周期。
- `AutoDiscovery.Enabled`：是否启动时/定时扫描游戏库。
- `ScanIntervalMinutes`：自动扫描周期（5–1440 分钟）。
- `AutoEnableFromLaunchers` / `AutoEnableFromCommonFolders`：新发现游戏是否自动启用。模板默认 `false`，推荐先人工确认进程名。
- `SearchRoots`：自定义游戏库根目录；扫描只向下枚举一层游戏文件夹，游戏目录内部最多搜索 6 层寻找候选 EXE。

扫描范围并非全盘穷举。WindowsApps 等受保护目录不递归扫描。托盘菜单手动扫描会立即运行扫描，即使自动发现设置被禁用。

## 自动化行为

1. 监控 `games.json` 中启用的进程名。
2. 第一个受管游戏出现时，读取并持久化当前 `OperatingMode`。
3. 如当前不是狂暴则切换狂暴，并检查状态反馈。
4. 多个受管游戏同时运行时维持狂暴。
5. 最后一个受管游戏退出时恢复进入游戏前模式并清理恢复状态。
6. 扫描器更新 `games.json` 后，守护进程检测文件修改并重新加载启用的游戏名单。

## 卸载

进入 `installer` 文件夹，双击 `Uninstall.bat`。卸载会移除计划任务并停止托盘/监控进程，但保留配置和日志，不主动更改当前性能模式。存在待恢复状态或受管游戏正在运行时会拒绝卸载，请先退出游戏并确认模式已恢复。

## 构建托盘程序

在 Windows PowerShell 5.1 中：

```powershell
.\tools\Build-Tray.ps1 -OutputPath .\YAOSHI-Tray-GameScan.exe
```

构建会使用 `Framework64` 的编译器和同目录程序集（若没有则回退到 `Framework`），避免混合 32/64 位 Framework 引用造成 `CS1703`。自定义 `assets/YAOSHI.ico` 为可选项；未提供时使用 Windows 默认图标。

## 目录结构

```text
src/        模式切换器、后台守护程序、游戏扫描器、C# 托盘程序
assets/     可选图标资源（缺省时使用 Windows 系统图标）
config/     示例配置（不含用户游戏清单）
installer/  安装、卸载及无窗口启动脚本
tools/      托盘程序构建脚本
.github/    Windows CI：PowerShell 语法、JSON 和 C# 编译检查
```

## 贡献

欢迎针对其他机械革命机型提供不含个人信息和认证材料的兼容性测试结果。请不要提交厂商二进制、抓包文件、账号令牌、MQTT 密码或真实个人游戏名单。见 [CONTRIBUTING.md](CONTRIBUTING.md) 和 [SECURITY.md](SECURITY.md)。

## License

MIT，详见 [LICENSE](LICENSE)。
