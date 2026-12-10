# Third-Party Notices & Module Licensing

This repository contains original source code written for **Flow 1.1 (流光 1.1)** alongside independent components that reference or interoperate with open-source projects. All third-party trademarks and proprietary software belong to their respective owners.

## 1. Split-Module License Overview

To avoid license incompatibility between copyleft (AGPL-3.0) and non-commercial terms (PolyForm Noncommercial 1.0.0), this repository is licensed on a **per-module basis**:

- **Core Repository & Original Components** (all directories **except** `src/starriver-share/` and `src/deployment-scripts/wireless-tools/share-compat/`): Licensed under the **GNU Affero General Public License v3.0 (AGPL-3.0)**. See [LICENSE](LICENSE).
- **StarRiver Share Compatibility Module** (`src/starriver-share/` and `src/deployment-scripts/wireless-tools/share-compat/`): Runs as an independent standalone process (`HwStarRiverWorker.exe`) and is governed by the **PolyForm Noncommercial License 1.0.0** due to its protocol interoperability reference to `SoulLinkIly/HiShare`. Strictly limited to personal, non-commercial study and research.

## 2. Open-Source Attributions

### SoulLinkIly/HiShare (Protocol Reference for StarRiver Share Compatibility Channel)
- **Affected Path**: `src/starriver-share/` (`HwShareX.Core`, `HwStarRiverWorker`, `HwShareX.App`, `HwShareX.Cli`) and `src/deployment-scripts/wireless-tools/share-compat/`
- **Attribution**: Copyright (c) 2026 LCH (<https://github.com/SoulLinkIly/HiShare>)
- **License**: **PolyForm Noncommercial License 1.0.0** (<https://polyformproject.org/licenses/noncommercial/1.0.0/>)
- **Scope**: HarmonyOS 5 / 6 / 7 LAN file-transfer interoperability (CoAP UDP 5684 discovery, TCP 5684 / DFile transfer engine, and optional LAN web drop). Strictly limited to personal, non-commercial study and research.

### shugen002/PCManager-MTK-Patch (Conceptual Inspiration for Experimental BLE Proxy)
- **Affected Path**: `src/wireless-ble-mode/`
- **Attribution**: `shugen002/PCManager-MTK-Patch`
- **License**: **GNU Affero General Public License v3.0 (AGPL-3.0)**
- **Scope**: Conceptual inspiration for replacing the vendor BLE adapter path; `src/wireless-ble-mode/` is an independent clean-room C++17 implementation using Windows native WinRT BLE APIs without code injection or inline hooking.

## 3. Third-Party Software: Excluded Packages and Vendored Slim Payload

### 3.1 Excluded from source control (obtain independently)

The following third-party software is **intentionally excluded** from Git source control and must be obtained independently by end users or builders from official sources:

1. **Huawei PCManager (华为电脑管家)**: Proprietary software owned by Huawei Technologies Co., Ltd. The full installer (`PCManager_Setup_14.0.7.310_x64.exe`, ~392 MB) and complete official packages are **not** distributed with this repository.
2. **FFmpeg**: Optional video encoding backend (LGPL / GPL depending on build configuration) referenced by the recording enhancement pipeline (`welook-native4k`) and `src/promo-studio/render_video.mjs`. Obtain from <https://ffmpeg.org/>.
3. **Google Chrome / Chromium**: Optional headless browser used only by `src/promo-studio/render_video.mjs` to render the promotional video locally.

### 3.2 Vendored slim payload (`slim/vendor/`, `feat/slim` branch only)

To keep the slim installation self-contained, the `feat/slim` branch vendors a minimal upstream FLOW 1.1 payload under `slim/vendor/`. These files are **not** covered by this repository's AGPL-3.0 / PolyForm licensing unless explicitly stated, and remain the property of their respective owners.

**Huawei official baseline files and data (third-party, rights reserved by Huawei):**

| File | Type |
| --- | --- |
| `slim/vendor/mods/native-baseline/HwSettings.official.exe` | Huawei-signed executable (valid Authenticode) |
| `slim/vendor/mods/native-baseline/ProductAdaptMgr.dll` | Huawei-signed DLL (valid Authenticode) |
| `slim/vendor/mods/native-baseline/OperationHomePage.dll` | Huawei-signed DLL (valid Authenticode) |
| `slim/vendor/mods/native-baseline/Recorder.official.dll` | Huawei-signed DLL (valid Authenticode) |
| `slim/vendor/mods/native-baseline/WeLook.official.exe` | Huawei-signed executable (valid Authenticode) |
| `slim/vendor/mods/native-baseline/softshelf_version.dat` | Huawei data file |
| `slim/vendor/mods/native-datfix/FeatureSwitch.dat` | Huawei data file |
| `slim/vendor/mods/native-datfix/MachineTypeList.dat` | Huawei data file |

**Prebuilt proxy binaries from the upstream payload (sources published under `src/`; AGPL-3.0 applies to the corresponding source):** `slim/vendor/mods/core-identity/version.dll`, `HwPcModHook.dll`, `HwPcModIdentityLoader.dll`, `slim/vendor/mods/hwmdcmod/HwMdcMod.dll`, `slim/vendor/extras/ble-mode/RealtekBTHuawei.dll`, `slim/vendor/extras/p2p/RealtekWiFi.dll`, `slim/vendor/extras/tablet-gpu-bypass/wtsapi32.dll`.

Provenance: extracted from the upstream FLOW 1.1 Setup package; per-file SHA-256 is recorded in `slim/vendor/VENDOR-SHA256.txt`. The Huawei materials are provided strictly for personal study and compatibility research, must not be redistributed or used commercially, and do not grant any rights to Huawei or other third-party components. If you are a rights holder and believe the vendored copy is inappropriate, please open an issue and it will be addressed promptly.
