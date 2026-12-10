<div align="center">

<img src="assets/FlowBrand.png" alt="流光 · FLOW 1.1 Logo" width="112" />

# 流光 · FLOW 1.1

**面向非官方 Windows 设备的华为电脑管家兼容性研究与体验增强开源底座**

<a href="LICENSE"><img src="https://img.shields.io/badge/License-AGPL%20v3.0%20%28Core%29-2B6CB0.svg" alt="License: AGPL v3.0 (Core)" /></a>
<a href="#本地编译指南"><img src="https://img.shields.io/badge/Platform-Windows%2010%2F11%20x64-0EA5E9.svg" alt="Platform: Windows 10/11 x64" /></a>
<a href="SECURITY.md"><img src="https://img.shields.io/badge/Official%20Binaries-Not%20Included-10B981.svg" alt="Official Binaries: Not Included" /></a>
<a href="THIRD_PARTY_NOTICES.md"><img src="https://img.shields.io/badge/StarRiver%20Share-PolyForm%20Noncommercial-F59E0B.svg" alt="StarRiver Share: PolyForm Noncommercial" /></a>

<br />

<img src="assets/FlowHero.png" alt="流光 · FLOW 1.1 主视觉" width="880" />

</div>

---

> [!IMPORTANT]
> **独立开源与合规声明**：本项目为独立开发者发起的个人学习研究与兼容性测试项目，**与华为技术有限公司无任何隶属、授权或合作关系**。本仓库**默认分支只包含自研源代码、编排脚本与文档**；`feat/slim` 分支额外内置 `slim/vendor/` 最小化上游负载，其中**包含华为官方签名的基线文件与上游数据文件**（清单与 SHA-256 见 [slim/vendor/README.md](slim/vendor/README.md)），这些文件**不属于本仓库 AGPL-3.0 / PolyForm 授权范围**，仅供个人学习研究，不得再分发或商用；仓库不包含华为电脑管家完整安装包。下载、编译或使用前，请务必完整阅读 [免责声明与使用须知 (DISCLAIMER.md)](DISCLAIMER.md) 与 [第三方许可说明 (THIRD_PARTY_NOTICES.md)](THIRD_PARTY_NOTICES.md)。

---

## 核心特性一览

| 特性维度 | 1.1 底座焕新亮点 | 对应源码模块 |
| :--- | :--- | :--- |
| **核心进程级硬件身份兼容层** | 零改 BIOS / 零改全局注册表，进程内 SMBIOS 与关键硬件信息兼容代理；基于每机 SHA-256 确定性派生，不含任何硬编码真实序列号。 | [`src/core-identity-compat`](src/core-identity-compat) |
| **零繁琐配置 · 安装即用** | 全新深色流光 WPF 安装外壳，免手动改注册表、免折腾脚本，自动完成基线校验、前置兼容、事务式备份与组件就绪，失败自动回滚。 | [`src/installer-shell`](src/installer-shell)<br/>[`src/deployment-scripts/installer`](src/deployment-scripts/installer) |
| **流光维护中心** | 一站式健康巡检、一键生成桌面诊断包、无线/蓝牙连接修复、僵尸 SoftAP 清理、分享双通道热切换与安全还原。 | [`src/maintenance-center`](src/maintenance-center)<br/>[`src/deployment-scripts/diagnostics-perf`](src/deployment-scripts/diagnostics-perf) |
| **突破录屏规格限制** | 深度重构录屏参数编排与编码管线，突破官方默认帧率与码率上限，**最高支持 4K 120FPS、100 Mbps 高码率录屏**。 | [`src/deployment-scripts/mods-orchestration/welook-engine`](src/deployment-scripts/mods-orchestration/welook-engine)<br/>[`src/deployment-scripts/mods-orchestration/welook-native4k`](src/deployment-scripts/mods-orchestration/welook-native4k) |
| **全能多屏协同** | 手机与平板协同全链路兼容优化；内存级 GPU 白名单兼容与跨进程虚拟网卡/VPN 过滤守卫，核心协同签名文件零修改。 | [`src/tablet-gpu-bypass`](src/tablet-gpu-bypass)<br/>[`src/deployment-scripts/identity-collab`](src/deployment-scripts/identity-collab) |
| **智能双通道华为分享** | 原生华为分享通道 + 自研「星河互联」局域网兼容通道并存，支持跨 HarmonyOS 5/6/7 稳定互传并在维护中心一键切换。 | [`src/starriver-share`](src/starriver-share)<br/>[`src/deployment-scripts/wireless-tools/share-compat`](src/deployment-scripts/wireless-tools/share-compat) |
| **广泛的多品牌网卡适配** | 以 `wireless-p2p-wificx`（WiFiCx P2P 虚拟网卡规范化 + 非白名单厂商回退 + Intel BLE 回退）与 `net_guard.h`（跨进程 VPN/虚拟网卡隔离）为主力，覆盖 **Intel / Qualcomm / MediaTek / Realtek 等大量主流无线网卡与大部分主流机型**（非全系保证，受具体驱动与硬件限制）；`wireless-ble-mode` 作为实验性探索模块保留。 | [`src/wireless-p2p-wificx`](src/wireless-p2p-wificx)<br/>[`src/wireless-ble-mode`](src/wireless-ble-mode) *(实验性)* |
| **PopupGuard v2 静默弹窗拦截** | 全新重构 v2（`2.0.0.0`）引擎：硬编码白名单保护管家与多屏协同防误杀、窗口几何校验、99%+ 噪声前置过滤与无锁规则快照、只读联动官方拦截清单且默认静默零打扰，并配套可视化记录与规则管理界面。 | [`src/popup-guard`](src/popup-guard)<br/>[`src/deployment-scripts/mods-orchestration/popupguard`](src/deployment-scripts/mods-orchestration/popupguard) |
| **纯代码宣传片引擎** | 开源 1.1 发布宣传片全套源码：WebGL2 液态极光着色器 + 134 BPM 纯 Python 立体声合成 + 1080p@60fps 无头渲染脚本。 | [`src/promo-studio`](src/promo-studio) |

---

## 仓库目录结构

```text
Flow-PCManager-1.1/
├── assets/                          # 100% 原创品牌视觉素材 (FlowBrand.png / FlowHero.png / Flow.ico)
├── docs/
│   ├── ARCHITECTURE.md              # 系统分层架构与十大核心模块技术详解
│   └── AUDIT-REPORT.md              # 开源发布前 DMCA / 隐私 / 二进制合规审计报告
├── src/
│   ├── core-identity-compat/        # C11 进程级硬件身份兼容层 (version.dll / HwPcModHook.dll / winHilinkSdkClient.dll)
│   ├── installer-shell/             # C# / WPF 流光现代安装向导外壳
│   ├── maintenance-center/          # C# / WPF 流光维护中心（巡检/诊断/切换/卸载）
│   ├── starriver-share/             # C# 星河互联 · 华为分享局域网兼容通道引擎（独立非商业模块）
│   ├── wireless-p2p-wificx/         # C++17 通用 WiFiCx P2P 虚拟网卡规范化代理与单元测试（1.1 主力无线兼容层）
│   ├── wireless-ble-mode/           # C++17 / CMake BLE Multi-Adv 代理（实验性/探索模块）
│   ├── tablet-gpu-bypass/           # C++17 / MASM64 平板协同内存级 GPU 兼容与跨进程网络守卫
│   ├── popup-guard/                 # C# PopupGuard v2 引擎、可视化记录管理界面与最小权限启动器
│   ├── deployment-scripts/          # PowerShell 5.1 部署、录屏编排、健康巡检与无线工具集
│   └── promo-studio/                # WebGL2 + Node.js + Python 1080p@60fps 发布宣传片工程
├── slim/                            # upstream-minus 精简安装配置（profile / 安装 / 校验 / 卸载）
│   └── vendor/                      # 最小化上游 FLOW 1.1 负载（含厂商签名文件与上游数据，非 AGPL）
├── .github/ISSUE_TEMPLATE/          # 规范化 Bug 反馈与架构建议模板
├── DISCLAIMER.md                    # 完整免责声明与四条使用须知
├── THIRD_PARTY_NOTICES.md           # 开源组件致谢与分模块许可边界说明
├── SECURITY.md                      # 安全设计底线与漏洞反馈渠道
├── CONTRIBUTING.md                  # 面向 2.0 / X.0 的贡献规范
└── LICENSE                          # GNU AGPL v3.0（仓库主体协议）
```

详细技术实现原理请参阅 [架构设计文档 (docs/ARCHITECTURE.md)](docs/ARCHITECTURE.md)。

---

## 版本路线图 · Roadmap

> **`1.0` 与 `1.1` 均为底座版本。** `1.1` 是对 `1.0` 的底座焕新与全面开源收口，**没有 `1.x` 后续迭代计划**；未来演进将直接迈向全新架构的 **`2.0`**，并持续探索 **`X.0`**。

```text
[1.0 初始底座]  ──▶  [1.1 底座焕新 · 正式开源]  ──▶  [2.0 下一代重构架构]  ──▶  [X.0 远期探索]
                         (无 1.x 计划)
```

---

## 本地编译指南

> [!NOTE]
> 除 `slim/vendor/` 内的上游 vendor 负载（含厂商签名文件与上游数据，不在 AGPL 范围内，见下文「关于 slim/vendor 上游负载与授权边界」）外，本仓库不托管 `.exe` / `.dll` 等二进制与第三方官方软件。以下各模块均可在 Windows 10/11 x64 环境使用标准工具链独立编译。

### 环境要求
- **Git 2.42+**（本仓库采用 Git SHA-256 对象格式，过旧版本 Git 客户端可能无法克隆）
- **Visual Studio 2022**（桌面 C++ 工作负载 + MASM64）或 **VS 2022 Build Tools**；编译 `core-identity-compat` 也可使用 **Zig**（`PATH` 或 `$env:ZIG_EXE`）
- **.NET Framework 4.8 Developer Pack**（系统自带 `csc.exe` 亦可）及 **.NET 8 SDK**（用于 `starriver-share`）
- **CMake 3.20+**（仅用于实验性 `wireless-ble-mode`）
- **PowerShell 5.1**（Windows 内置）

### 分模块构建命令

```powershell
# 0. 编译核心进程级硬件身份兼容层 (输出: src/core-identity-compat/build/version.dll & winHilinkSdkClient.dll)
#    注：需在 VS 2022 x64 开发者命令行下运行，或提前配置 zig（PATH / $env:ZIG_EXE）
powershell -ExecutionPolicy Bypass -File src\core-identity-compat\build.ps1

# 1. 编译流光维护中心 (输出: src/maintenance-center/build/HwPcModMaintenance.exe)
cmd /c src\maintenance-center\build.cmd

# 2. 编译通用 WiFiCx P2P 代理与单元测试 (输出: src/wireless-p2p-wificx/build/RealtekWiFi.dll)
#    注：脚本末尾的导出序数转发测试依赖本机已安装官方电脑管家以提供原厂 RealtekWiFi.dll
cmd /c src\wireless-p2p-wificx\build.cmd

# 3. 编译平板协同 GPU 内存兼容代理 (输出: src/tablet-gpu-bypass/build/wtsapi32.dll)
cmd /c src\tablet-gpu-bypass\build.cmd

# 4. 编译 BLE Multi-Adv 兼容代理 (CMake，实验性 / 可选)
cmake -S src\wireless-ble-mode -B src\wireless-ble-mode\build -A x64
cmake --build src\wireless-ble-mode\build --config Release

# 5. 编译星河互联 · 华为分享兼容通道
dotnet build src\starriver-share\HwStarRiverWorker\HwStarRiverWorker.csproj -c Release

# 5.5 编译 PopupGuard v2 静默弹窗拦截 (输出: src/popup-guard/build/PopupGuard*.exe)
cmd /c src\popup-guard\build.cmd

# 6. 编译流光安装外壳并封装自备的核心安装包
powershell -ExecutionPolicy Bypass -File src\installer-shell\Build-Shell.ps1 `
  -CoreExe "<路径到你本地构建的核心载荷.exe>" `
  -OutSetupExe ".\dist\Flow-1.1-Setup.exe"
```

> **关于第三方基础软件**：如需打包完整运行环境，请自行从官方渠道合法获取对应版本的电脑管家基础安装包及 FFmpeg；本仓库不随附华为电脑管家完整安装包与 FFmpeg 官方发行包。`slim/vendor/` 仅包含 slim 安装所需的最小化上游负载（含华为官方签名基线文件与上游数据），该目录中的第三方文件不适用 AGPL-3.0 授权，仅供个人学习研究。

---

## 关于 slim/vendor 上游负载与授权边界

`slim/vendor/` 是为了让 slim 安装流程不依赖手工解包的外置目录而内置的最小化上游负载（存在于 `feat/slim` 分支）：

- **内容**：`slim-profile.json` 选中的 mods 组件（`native-baseline`、`native-datfix`、`core-identity`、`hwmdcmod`、`user-settings`、`bios-guard`、`collaboration-unlock`）所需脚本与二进制，以及 `ble-mode`、`p2p`、`tablet-gpu-bypass`、`hwmirror-fix`、`unified-identity` 等 extras；
- **来源**：上游 FLOW 1.1 Setup 解包产物，逐文件 SHA-256 记录在 [`slim/vendor/VENDOR-SHA256.txt`](slim/vendor/VENDOR-SHA256.txt)；
- **权利归属**：华为官方签名的基线文件（`HwSettings.official.exe`、`ProductAdaptMgr.dll`、`OperationHomePage.dll`、`Recorder.official.dll`、`WeLook.official.exe`）与上游数据文件（`FeatureSwitch.dat`、`MachineTypeList.dat`、`softshelf_version.dat`）的著作权归原权利人所有，**不属于本仓库 AGPL-3.0 / PolyForm 授权范围**；其余预编译代理二进制的对应源码在本仓库 `src/` 下以 AGPL-3.0 公开；
- **使用限制**：仅随本仓库用于个人学习研究与兼容性测试，不得再分发、商用或以本仓库名义对外发布；如需长期使用，请自行从官方渠道获取基础软件并遵守其用户协议。

如权利人认为该 vendor 副本存在不当之处，请通过仓库 Issue 联系，我们会及时处理。

---

## 使用须知与免责摘要

使用本项目任何代码、脚本或构建产物前，请确认同意以下四条原则（完整法律声明见 [DISCLAIMER.md](DISCLAIMER.md)）：

1. **请自行评估设备环境**，下载即视为知晓并接受可能存在的闪退、功能异常、兼容失败等风险；软件**不提供一对一答疑与强制适配**。
2. **请勿因小问题反复私信追问**；反馈需附带**设备型号、系统版本、复现步骤、报错 / 截图**（建议使用维护中心一键生成桌面诊断包），仅描述“用不了”“打不开”的信息不予处理。
3. **欢迎提交针对核心功能、架构优化、可落地的修改建议**；无依据吐槽、索取定制功能、重复无效反馈不会纳入开发规划。
4. **请严格遵守分模块开源与非商业边界**：仓库主体源码基于 AGPL-3.0 开源，任何修改与二次分发均须依法公开完整源码，**严禁闭源二次打包与未经授权的收费倒卖**；`src/starriver-share/` 模块及预构建测试分发包严格限于个人非商业学习研究。测试软件风险已充分告知，使用过程产生的数据损失或设备异常由使用者自行承担。

---

## 开源协议与致谢

本仓库采用**分模块授权**（详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)）：

- **仓库主体自研源码**（除下方独立分享模块外）：基于 **[GNU Affero General Public License v3.0 (AGPL-3.0)](LICENSE)** 开源。
- **`slim/vendor/` 上游负载**（`feat/slim` 分支）：为 slim 安装内置的最小化上游 FLOW 负载，其中华为官方签名文件与上游数据**不适用 AGPL-3.0 / PolyForm 授权**，仅限个人学习研究。
- **星河互联分享兼容模块**（独立进程模块 `src/starriver-share/` 及配套部署脚本 `src/deployment-scripts/wireless-tools/share-compat/`）：部分局域网互操作协议参考开源项目 **[SoulLinkIly/HiShare](https://github.com/SoulLinkIly/HiShare)**（Copyright (c) 2026 LCH），适用 **[PolyForm Noncommercial License 1.0.0](https://polyformproject.org/licenses/noncommercial/1.0.0/)**，仅限个人非商业学习研究。
- 若本仓库对你的技术研究有所帮助，欢迎点亮 **Star** 或提交高质量 **Pull Request** 共同构建 **2.0**！
