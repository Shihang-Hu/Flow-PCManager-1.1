# 流光 · FLOW 1.1 开源合规与安全脱敏审计报告

本报告记录 `Flow-PCManager-1.1-OpenSource` 仓库在首次初始化 Git 提交前的自动化合规与安全审计结果。

> **适用范围说明（2026-12-12 追加）**：本报告的审计对象是默认分支（`main`）的初始开源发布树。此后 `feat/slim` 分支为自包含 slim 安装新增了 `slim/vendor/` 最小化上游负载（15 个二进制/数据文件：5 个华为官方签名基线文件、3 个上游数据文件、7 个上游预编译代理二进制）。该目录不随默认分支发布，其华为官方文件与数据不属于本仓库 AGPL-3.0 / PolyForm 授权范围。因此第 1 节「第三方二进制剥离 = 0 个」的结论仅适用于 `main` 默认分支；`feat/slim` 分支的合规口径见 [README.md](../README.md) 与 [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md)。

---

## 1. 审计总览

| 审计维度 | 检查项 | 审计结果 | 状态 |
| :--- | :--- | :--- | :---: |
| **仓库体量** | 总文件数 / 总体积（不含 `.git`） | **213 文件 / ~2.95 MB** | PASS |
| **核心身份兼容层脱敏** | `src/core-identity-compat/smbios_blob.h` 及 `identity_core.h` / `version.c` | 全量模板序列号均为 `TEMPLATE00000000`、UUID 为全零占位，运行期 SHA-256 每机派生，**0 真实设备序列号** | PASS |
| **第三方二进制剥离** | `.exe` / `.dll` / `.sys` / `.bin` / `.dat` / `.pdb` / `.obj` / `.lib` / `.zip` / `.7z` / `.mp4` / `.wav` / `.msi` / `.cab` | **0 个** | PASS |
| **视觉素材原创性** | 二进制图像资源盘点 | 仅 3 个原创素材：`assets/FlowBrand.png` (154.7 KB)、`assets/FlowHero.png` (409.7 KB)、`assets/Flow.ico` (211.8 KB) | PASS |
| **个人隐私与开发机路径脱敏** | 个人用户名、本机绝对开发路径、私钥 / Token / 个人邮箱模式全盘正则扫描 | **0 命中** | PASS |
| **硬件测试样例脱敏** | `src/wireless-p2p-wificx/test_proxy.cpp` 单元测试适配器地址 | 已全部替换为合成测试 MAC（保留 UAA/LAA 位语义以保证单测完整） | PASS |
| **构建脚本可移植性** | 全部 `.cmd` / `.ps1` / `.mjs` 构建与渲染脚本 | 已全面改写为相对路径（`%~dp0` / `$PSScriptRoot` / `import.meta.url`）与环境变量覆盖 | PASS |
| **开源许可与合规文档** | `LICENSE` / `DISCLAIMER.md` / `THIRD_PARTY_NOTICES.md` / `SECURITY.md` / `CONTRIBUTING.md` / `.github/ISSUE_TEMPLATE/*` | 全部就绪，包含独立非官方声明、四条使用须知及 `SoulLinkIly/HiShare` (PolyForm Noncommercial 1.0.0) 致谢 | PASS |

---

## 2. 已完成的清洗与加固动作

1. **剥离所有非自研二进制与媒体大文件**：
   - 未纳入任何华为官方安装包、官方签名 DLL/EXE、官方图标资源、`ffmpeg.exe`、安装包 `.exe` 或成品 `.mp4`/`.wav`。
   - `.gitignore` 已默认屏蔽全部编译输出、二进制文件、安装包、媒体文件、证书私钥与临时日志，防止后续误提交。
2. **去除重复目录与陈旧构建哈希**：
   - 合并去除了 `src/deployment-scripts/identity-collab/nfcqr` 重复目录（保留 `src/deployment-scripts/mods-orchestration/nfcqr`）。
   - 重置 `src/installer-shell/BuildInfo.cs` 为干净模板默认值。
3. **脚本与路径全面脱敏**：
   - `src/deployment-scripts/mods-orchestration/nfcqr/apply-native-page.ps1` 移除硬编码用户名路径，改为占位符与通用正则兼容替换。
   - `src/maintenance-center/build.cmd`、`src/tablet-gpu-bypass/build.cmd`、`src/wireless-p2p-wificx/build.cmd`、`src/installer-shell/Build-Shell.ps1`、`src/promo-studio/render_video.mjs` 全部切换为相对路径并支持自动探测 VS 2022 工具链 / 环境变量覆写。
4. **单元测试数据与核心身份兼容层脱敏**：
   - `src/wireless-p2p-wificx/test_proxy.cpp` 中 6 组多品牌网卡测试样例的 MAC 地址已统一替换为合成测试地址；
   - `src/core-identity-compat/` 采用纯模板 + 每机 SHA-256 确定性派生架构（`identity-v3.3.0`），彻底剥离旧版硬编码序列号与个人调试路径；`build.ps1` 支持 `zig cc` 与 MSVC `cl.exe` 双工具链相对路径构建；
   - `src/deployment-scripts/installer/compat/` 仅纳入纯 PowerShell 安装前置兼容脚本，不含任何二进制文件。

---

## 3. 发布到 GitHub 时的操作建议

- **Git 源码分支（`main`）**：仅推送本仓库已提交的干净源码（< 3 MB），保持仓库轻量且 100% 合规。
- **成品分发（GitHub Releases）**：
  - 如需公开宣传片成品（`流光-FLOW-1.1-发布宣传片.mp4`），建议作为附件上传至 **GitHub Releases**，切勿直接 `git add` 进代码库；
  - 若分发自研可执行构件，请确保仅分发自研编译产物或由用户自行合法获取官方基础安装包，并附带 `SHA-256` 校验值与免责声明。
