HwPcMod 协同网络守护与平板独显内存代理（签名安全版 · wtsapi32.dll）
======================================================================

原理说明
--------
在 C:\Program Files\Huawei\PCManager\ 部署轻量级、启用 CFG 兼容的代理 wtsapi32.dll，
磁盘上所有华为官方 DLL（包括 MultiMediaCodec.dll、libsoftbus_*.dll、libnstackx_util.dll 等）
保持 100% 华为官方原版与有效数字签名（确保 VerifyMirrorPEFiles 校验 100% 通过，彻底消除 -903 协同超时）。

四大纯内存增强能力（1.1beta6-r6 起）：
1. 平板独显检查内存绕过（PCManager.exe / HwMdcCenter.exe / HwExScreen.exe）：
   - 内存拦截 MultiMediaCodec.dll!ConditionCheck::IsUsingDisCreteCard() 返回 false；
   - 混合显卡笔记本打开平板页不再弹出“无法使用多屏协同，请修改显卡设置后重试”；
   - 若本机曾安装旧版 r4 磁盘修改版 MultiMediaCodec.dll，安装脚本会自动还原为官方签名原版。
2. VPN / TUN / 虚拟网卡统一隔离（HwDistributedMainService.exe / HwMdcCenter.exe / HiConnectivityService.exe）：
   - 内存过滤 singbox_tun / Clash / Mihomo / WireGuard / Tailscale / ZeroTier / EasyTier / aTrust /
     VMware / VirtualBox / WSL / vEthernet 等虚拟隧道网卡（含 198.18.0.0/15 Fake-IP），
     防止 DSoftBus / NStackX 选错虚拟 IP 导致多屏协同与局域网发现超时；
   - 当本机全是虚拟网卡时自动安全回退，绝不返回空列表。
3. 跨进程 WiFiCx P2P SoftAP 名称归一化：
   - 覆盖 libnstackx_util.dll、plugins\nstackx_util.dll 与 plugins\SynergyService.dll；
   - 将 Win11 WiFiCx 虚拟网卡描述自动补全 "Wi-Fi Direct" 标识，确保 DSoftBus 正确识别 P2P 通道。
4. DSoftBus 真实物理局域网 IPv4 解锁（多屏协同局域网直连受益）：
   - 华为电脑管家 14.0.7.310 Windows 版的 libsoftbus_adapter.dll!GetNetworkIpByIfName() 被硬编码返回 -1；
   - 内存 IAT Hook 为 libsoftbus_server.dll 提供真实物理有线/Wi-Fi 的 IPv4 与子网掩码，打通局域网直连基础。

安全降级开关（排障用，默认全部开启）：
- C:\ProgramData\HwPcMod\tablet-gpu\disabled.flag  ：仅关闭平板独显绕过
- C:\ProgramData\HwPcMod\net-guard\disabled.flag   ：关闭 VPN 过滤、WiFiCx 归一与 LAN IP 钩子
- C:\ProgramData\HwPcMod\net-guard\no-lan-ip.flag  ：仅关闭 GetNetworkIpByIfName 钩子

卸载或运行 Run-Restore.cmd 即可彻底移除 wtsapi32.dll。
