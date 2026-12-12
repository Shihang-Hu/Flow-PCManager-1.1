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
| `slim/vendor/` | 仓库内置的 FLOW 1.1 最小 payload（约 5.7 MB，含 `native-baseline`）；含来源/哈希说明 [`vendor/README.md`](vendor/README.md) |

## 二、前置条件

- Windows 10/11 x64，管理员权限，**PowerShell 7**（脚本会以 `pwsh.exe` 运行上游子脚本）。
- **官方电脑管家 14.0.7.310(C233) 已安装且完整**，WUCS/WUCSProxy 服务存在：
  `C:\Users\shiha\Downloads\PCManager_Setup_14.0.7.310(C233)_x64.exe`（约 392 MB，需单独安装，**不入库**）。
- 仓库内置 `slim/vendor` 已包含本 profile 需要的最小 FLOW payload（约 5.7 MB），
  因此**不再需要手动解包上游流光安装包**。
  如需改用外部上游包，仍可显式传入：

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File slim\Install-SlimProfile.ps1 `
  -PackageDir 'D:\path\to\flow-1.1-package'
```

上游 `pcmanager\PCManager_Setup_14.0.7.310_x64.exe` 等大文件不入库；`slim/vendor` 只放 profile 选中组件和 extras 的非大文件 payload。

## 三、安装

```powershell
# 先看计划，不改系统
pwsh -NoProfile -ExecutionPolicy Bypass -File slim\Install-SlimProfile.ps1 -DryRun

# 正式安装
pwsh -NoProfile -ExecutionPolicy Bypass -File slim\Install-SlimProfile.ps1
```

安装流程：

1. 读取 `slim/vendor/mods/installer-manifest.json`，按 `slim-profile.json` 过滤组件；
2. 生成 `C:\ProgramData\HwPcMod\slim-profile\installer-manifest.slim.json`；
3. 复制上游 `mods\Install.ps1` 到私有状态目录，把内部 `powershell.exe` 子调用替换为 `pwsh.exe`；
4. 调用上游 `mods\prepare-mod-phase.ps1` 做服务快照/停服；
5. 调用上游 `mods\Install.ps1 -Manifest <slim>`，保留上游备份、SHA-256 校验和失败回滚；
6. `prepare-mod-phase -Restore` 恢复服务；
7. 运行上游 extras：BLE 代理、WiFiCx P2P 代理、wtsapi32 GPU/网络守卫、HardwareHal 崩溃修复、
   `unified-identity`、BasicService 身份、防火墙；BLE/P2P 遇到旧版残留代理被拒时自动按 `-Force` 重试；
8. BasicService 身份步骤会再次用 `prepare-mod-phase` 停服快照，把统一身份的 `version.dll` 复制到
   `C:\Program Files\Huawei\BasicService\version.dll`，再恢复服务；
9. post-start 执行上游 `user-settings`，并注册 `HwPcModSlim-UserSettingsGuard` 登录任务
   （经隐藏启动器 `Run-UserSettingsGuard.vbs` 调用 pwsh，登录后不弹出命令行窗口），
   持续复应用 `AutoDiscovery=1`（电脑管家启动会把它改回 0）；
10. 修复 Windows 外壳中残留的 XX 品牌名：白标（XX）安装包在身份伪装生效前写入了
    `XXXXXX图片查看器` / `XXXXXX Share`（MuiCache）、`XXXXXX\PCManager\XX电脑管家.lnk`
    （开始菜单快捷方式，任务管理器“应用”行的名称即取自该外壳注册项）和
    `XX电脑管家（多屏协同和官方驱动）`（设置 → 应用列表）等占位名，身份生效后不会自动刷新；
    脚本 `Repair-ShellBrandCache.ps1` 会就地改写为新品牌名并备份原值（`-Restore` 可回滚），
    公共开始菜单与 HKLM 应用列表项需要管理员权限；重新打开任务管理器后应用名即变为「华为电脑管家」。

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

extras：`ble-mode`、`p2p`、`tablet-gpu-bypass`、`hwmirror-fix`、`unified-identity`、
`basic-service-identity`、`firewall`。

联调中确认的两个关键点：

- `unified-identity`：上游用于消除 identity 的双 SN 分裂（SMBIOS Type 1/3 vs Type 2/registry/NFC）
  并生成每机唯一 SN/UUID；会改写 `version.dll`/`HwPcModHook.dll`，因此 Verify 对这两个文件在
  该组件启用时改为检查统一身份状态而不是 payload hash。
- `basic-service-identity`：把统一身份 `version.dll` 复制到 `C:\Program Files\Huawei\BasicService\`。
  缺失时 BasicService 的 HOTA/云身份是空的（`udid:""`、`deviceId:""`、`DeviceName:Standard`），
  多屏协同会在安全认证阶段失败；补齐后 HOTA 身份变为 `VanGoghH/C233/VGHH-XX-PCB`。

明确**不安装 `share-compat`**：本机 MediaTek BLE 代理必然走 `runtime_ble_hci_fallback`，
`HwStarRiverWorker` 会以 `effective_mode=compat` 接管 5684 端口，但它会“忽略华为账号认证帧”，
导致手机报“安全认证失败或连接超时”。因此默认 profile 使用原生协同/认证路径，不部署该 worker。

**身份统一后必须重新登录一次华为账号**（PC 与手机登录同一账号）：旧设备凭据仍绑定旧 SN/UDID，
会继续报安全认证失败；退出后重新登录即可刷新。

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

- 上游组件、身份和无线代理均来自 FLOW 1.1 包，本分支不再自行编译这些二进制；这些 payload 已复制到 [`slim/vendor`](vendor/README.md)（来源与 SHA-256 见该目录），上游升级后需重新同步 vendor 并确认 profile 组件 ID。
- `slim/vendor` 含上游闭源/官方基线文件，属于上游 FLOW 设计资源，不等同于本仓库 AGPL/PolyForm 授权范围；官方电脑管家 392 MB 安装包不入库，需单独安装。
- 多屏协同仍需官方电脑管家完整安装、WUCS 服务、登录同一华为账号及手机侧条件。
- `HwMdcMod` 只提供控制中心保活，不负责手机发现；发现行为依赖身份/native-datfix/用户设置和蓝牙/Wi-Fi 环境。
- 本机验证记录（2026-12-11）：官方电脑管家 14.0.7.310；上游 slim manifest 安装 **17 项检查通过、0 失败、0 警告**；
  `Verify-SlimProfile.ps1` 复核 **PASS（0 warnings）**（上游 identity `CECE1796`、loader `D74E13E0`、
  HwMdcMod `C5638F27`、Realtek 代理 `0473D3A5`/`A1DAF396`、wtsapi32 `5F53E01B` 均与上游 payload 一致）；
  控制中心可通过 `HwMdcUI.exe OpenSuperDevice` 打开，`AutoDiscovery=1` 由守护任务保持。
- **最终联调结果：多屏协同连接成功。** 成功所需的三项收尾为：
  1. `basic-service-identity` 补齐 BasicService 身份（HOTA 显示 `VanGoghH/C233/VGHH-XX-PCB`）；
  2. 不启用 share-compat compat worker（避免 5684 账号认证帧被忽略）；
  3. 身份统一后在电脑管家退出并重新登录同一华为账号，刷新设备凭据。
- P2P 旧残留代理需 `-Force` 的场景已由安装器自动处理（首次失败后按 `-Force` 重试）。
