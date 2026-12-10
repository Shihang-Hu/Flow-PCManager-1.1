# Vendored upstream FLOW 1.1 payload (slim profile subset)

This directory makes the slim installer independent from a manually extracted
FLOW 1.1 setup directory.  It contains only the payload files referenced by
`slim-profile.json`:

- `mods/` — upstream mods orchestrator (`Install.ps1`, `Uninstall.ps1`,
  `prepare-mod-phase.ps1`, manifests) plus the selected component payloads:
  `native-baseline`, `native-datfix`, `core-identity`, `hwmdcmod`,
  `user-settings`, `bios-guard`, `collaboration-unlock`.
- `extras/` — upstream base extras used by the profile: `ble-mode`, `p2p`,
  `tablet-gpu-bypass`, `hwmirror-fix`, `unified-identity`.

Source provenance:

- Upstream package: `华为电脑管家流光版-1.1-Setup.exe`
  - SHA-256 `145D24DC6C2019B13B0447F0134F7F620969634135B362AA636BD9073CA89DE6`
- Extracted payload used for this copy:
  `build/tools/flow-core-extract/{app}` (gitignored local extraction).

Not vendored:

- `pcmanager/PCManager_Setup_14.0.7.310_x64.exe` (official PC Manager setup,
  ~392 MB). It exceeds GitHub's 100 MB per-file limit and is kept as an
  external installation prerequisite. The slim installer only works after
  official PC Manager 14.0.7.310 has been installed.
- Unselected upstream components (RemotePC, recording, color, display,
  sound, popup guard, share-compat, etc.).

Licensing / redistribution note: the Huawei official baseline files
(`HwSettings.official.exe`, `ProductAdaptMgr.dll`, `OperationHomePage.dll`,
`Recorder.official.dll`, `WeLook.official.exe`) and the upstream data files
(`FeatureSwitch.dat`, `MachineTypeList.dat`, `softshelf_version.dat`) are
third-party materials and are **not** covered by this repository's
AGPL-3.0/PolyForm licensing; they are vendored here only for the personal
slim build of this fork and must not be redistributed or used commercially.
The prebuilt proxy binaries correspond to sources published under `src/`
and are distributed under AGPL-3.0. See `THIRD_PARTY_NOTICES.md` for the
authoritative list.

`VENDOR-SHA256.txt` records the SHA-256 of every file in this directory.
