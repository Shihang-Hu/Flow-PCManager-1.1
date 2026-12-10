# FLOW SlimProfile（上游减法分支）

本分支不再维护一套自编的最小安装器。它从 **上游 FLOW 1.1 完整包**出发，只做减法：
保留上游组件定义、上游 payload（identity、native-datfix、HwMdcMod、无线代理等）和上游
安装/备份/回滚逻辑，通过一个声明式 profile 选择多屏协同所需的最小子集。

旧的自编实现完整保留在备份分支：

```text
backup/feat-slim-20261211-041957
```

当前 `feat/slim` 的基点就是上游 `main`，上游代码全部保留；本分支只新增 `slim/` 目录。

## 一、文件

| 文件 | 作用 |
| :--- | :--- |
| `slim/slim-profile.json` | 组件白名单、extras 白名单、排除清单 |
| `slim/Install-SlimProfile.ps1` | 从上游 manifest 生成 slim manifest，调用上游 `mods\Install.ps1`、extras 和 post-start 用户设置 |
| `slim/Verify-SlimProfile.ps1` | 校验部署文件哈希、Prism 模块、服务、WUCS、防火墙和用户设置守护任务 |
| `slim/Uninstall-SlimProfile.ps1` | 恢复 extras、移除守护任务、调用上游 `mods\Uninstall.ps1` |

## 二、前置条件

- Windows 10/11 x64，管理员权限，**PowerShell 7**（脚本会以 `pwsh.exe` 运行上游子脚本）。
- **官方电脑管家 14.0.7.310(C233) 已安装且完整**，WUCS/WUCSProxy 服务存在。
- 已解包的上游 FLOW 1.1 包目录（包含 `Install-V2.ps1`、`mods\`、`extras\`、`pcmanager\`）。
  安装器默认查找 `<repo>\build\tools\flow-core-extract\{app}`，也可显式传入：

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File slim\Install-SlimProfile.ps1 `
  -PackageDir 'D:\path\to\flow-1.1-package'
```

上游 payload 不提交到 git；`build/tools/...` 只是本机解包副本。

## 三、安装

```powershell
# 先看计划，不改系统
pwsh -NoProfile -ExecutionPolicy Bypass -File slim\Install-SlimProfile.ps1 -DryRun

# 正式安装
pwsh -NoProfile -ExecutionPolicy Bypass -File slim\Install-SlimProfile.ps1
```

安装流程：

1. 读取上游 `mods\installer-manifest.json`，按 `slim-profile.json` 过滤组件；
2. 生成 `C:\ProgramData\HwPcMod\slim-profile\installer-manifest.slim.json`；
3. 复制上游 `mods\Install.ps1` 到私有状态目录，把内部 `powershell.exe` 子调用替换为 `pwsh.exe`；
4. 调用上游 `mods\prepare-mod-phase.ps1` 做服务快照/停服；
5. 调用上游 `mods\Install.ps1 -Manifest <slim>`，保留上游备份、SHA-256 校验和失败回滚；
6. `prepare-mod-phase -Restore` 恢复服务；
7. 运行上游 extras：BLE 代理、WiFiCx P2P 代理、wtsapi32 GPU/网络守卫、HardwareHal 崩溃修复、防火墙；
   BLE/P2P 遇到旧版残留代理被拒时自动按 `-Force` 重试；
8. post-start 执行上游 `user-settings`，并注册 `HwPcModSlim-UserSettingsGuard` 登录任务，
   持续复应用 `AutoDiscovery=1`（电脑管家启动会把它改回 0）。

安装日志：`C:\ProgramData\HwPcMod\slim-profile\logs\install-*.log`。

## 四、Profile 选中的组件

默认安装（`slim-profile.json`）：

- `native-baseline`：恢复官方 14.0.7.310 基线文件；
- `native-datfix`：官方加密的 `MachineTypeList.dat` / `FeatureSwitch.dat`；
- `core-identity`：上游 identity-v2 `version.dll` / `HwPcModHook.dll` / `HwPcModIdentityLoader.dll`；
- `hwmdcmod`：控制中心保活模块（上游 v3 已禁用瓦片注入）；
- `user-settings`：HKCU 华为分享/发现/剪贴板开关；
- `bios-guard`：阻止身份伪装触发的华为 BIOS 刷写；
- `collaboration-unlock`：`HKLM\SOFTWARE\WUCS\installService=TRUE`（64/32 位）。

extras：`ble-mode`、`p2p`、`tablet-gpu-bypass`、`hwmirror-fix`、`share-compat`、`unified-identity`、`firewall`。

其中两个 extras 是上游完整安装器的关键多屏协同前置，精简 profile 一开始漏掉后表现为
“手机能发现电脑，但协同失败/电脑蓝牙异常”：

- `share-compat`：部署 `HwStarRiverWorker.exe` 无缝分享兼容通道。本机 BLE 代理日志会报
  `rtk_and_fd54_failed_winrt_fallback`，此时通道自动进入 `effective_mode=compat`，由它接管
  分享/协同蓝牙通道；
- `unified-identity`：上游用于消除 identity 的双 SN 分裂（SMBIOS Type 1/3 vs Type 2/registry/NFC）
  并生成每机唯一 SN/UUID；会改写 `version.dll`/`HwPcModHook.dll`，因此 Verify 对这两个文件在
  该组件启用时改为检查统一身份状态而不是 payload hash。

明确排除：RemotePC 全套、录屏/4K、专业色彩/ICC、显示管理、HUAWEI SOUND、弹窗拦截、NFC QR、
share-compat 通道、2.0 remote identity、anim-safe、update-lock、popupguard 等。

## 五、验证与回滚

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File slim\Verify-SlimProfile.ps1
pwsh -NoProfile -ExecutionPolicy Bypass -File slim\Uninstall-SlimProfile.ps1
```

`Verify-SlimProfile.ps1` 会对比上游 payload 与 PCManager 目录中的 7 个代理/身份 DLL、
Prism 模块行、6 个服务、WUCS installService（64/32）、防火墙规则和用户设置守护任务。

卸载使用上游 `mods\Uninstall.ps1` 的状态与备份；官方电脑管家本身不会被卸载。

## 六、已知边界

- 上游组件、身份和无线代理均来自 FLOW 1.1 包，本分支不再自行编译这些二进制；上游升级后需重新确认 profile 组件 ID 与 payload 路径。
- 多屏协同仍需官方电脑管家完整安装、WUCS 服务、登录同一华为账号及手机侧条件。
- `HwMdcMod` 只提供控制中心保活，不负责手机发现；发现行为依赖身份/native-datfix/用户设置和蓝牙/Wi-Fi 环境。
- 本机验证记录：官方电脑管家 14.0.7.310；上游 slim manifest 安装 **17 项检查通过、0 失败、0 警告**；
  `Verify-SlimProfile.ps1` 复核 **PASS（0 warnings）**（上游 identity `CECE1796`、loader `D74E13E0`、
  HwMdcMod `C5638F27`、Realtek 代理 `0473D3A5`/`A1DAF396`、wtsapi32 `5F53E01B` 均与上游 payload 一致）；
  控制中心可通过 `HwMdcUI.exe OpenSuperDevice` 打开，`AutoDiscovery=1` 由守护任务保持。
- P2P 旧残留代理需 `-Force` 的场景已由安装器自动处理（首次失败后按 `-Force` 重试）。
