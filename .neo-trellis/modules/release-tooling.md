# Release tooling

## Scope and entry points

Observed implementation: `tools/build_release_dist.ps1` builds complete Windows
and Linux game packages; `tools/build_gateway_dist.ps1` updates Gateway packages
only. `tools/godot_voxel_toolchain.py` and its PowerShell wrapper validate pinned
engine/template artifacts and prepare isolated export projects.
`tools/build_manifest.py` records source identity and shipped file hashes;
`tools/package_linux_release.sh` creates the archive with executable permissions.
The release procedure and validation limits are in
[`docs/release-candidate.md`](../../docs/release-candidate.md).

## Installation boundary

Confirmed release contract: a failed build must not overwrite the existing
platform release. Full-release Gateway builds receive explicit output paths
under `.release-staging-*`; game exports, checks, manifests and archive creation
finish there before `Install-StagedRelease` replaces Windows, Linux and the Linux
archive. Its backups restore the old package on installation failure.

Observed correction (2026-11-11): the former Linux Gateway builder used its
default output inside the published `godot/dist/linux` before staging installation.
A later game export failure could leave old game/new Gateway files and invalidate
the old manifest. Both Gateway targets now build under full-release staging.
After successful installation, recordings in old package `can_gateway/output`
are moved from backups to `output/release-build-residue`; failed builds or installs
retain recordings in the original/restored packages.

Gateway-only updates deliberately target `dist/can_gateway` and
`godot/dist/linux/can_gateway`. They do not rebuild the game or Linux archive;
do not confuse this narrower command with a complete release.

## Focused verification

Observed correction (2026-11-13): frozen Gateway smoke must discover adjacent
DBCs recursively (`rglob`), because the active catalogs are isolated under
`dbc/legacy`, `dbc/standard_rt` and `dbc/sy80u`. The former flat `glob` rejected
a complete package before startup. A standalone Windows candidate passed
Web/DBC loading and calibration-restart smoke after this check was corrected.

`tools/tests/test_build_release_dist.py` executes real PowerShell orchestration
against temporary directory trees with native builders stubbed. It verifies
export failure, installation rollback and successful artifact/residue placement.
This establishes staging behavior, not successful native builds or exports.
Toolchain and Gateway-only tests live alongside it. Use the client
[validation budget](godot-client/validation-budget.md) to select any additional
packaged runtime gate; do not overwrite existing packages merely to run a test.

## Launcher Windows assembly consumer（2026-11-16）

External C:/code/launcher/scripts/build_runtime_assets.py consumes this repository's verify_model_source_assets.py, godot_voxel_toolchain.py stage-project, build_exe.py --dist-dir and build_manifest.py. It exports only Windows into a unique Launcher build/release-inputs directory, verifies the Terrain3D DLL, copies notices and existing required map packs, and retains per-component provenance. No game source edits, production godot/dist replacement, Linux build or map regeneration occur. Launcher build_windows.ps1 invokes this by default; explicit game+gateway directories select reuse. r22 full pipeline, 151-file integrity and packaged game-to-Gateway telemetry/stop smoke passed.

## r26 重新分发（2026-11-16）

当前发行 `C:/code/launcher/dist/ExcavatorLauncher-r26`，下一版 r27，保留旧版本。完整重建游戏、Gateway/Web、Tauri custom-protocol 桌面、service、Adapter；ICT 仍 r17，construction/urban 复用现有 PCK。
包含前墙 v2.1：经过水平投影径向最远点，法向为上车水平朝向，允许初始负距离；0.5m 网格、2/3px 三角带线条及提高可见度；总启用开关旁错误反馈和 HUD pop 元数据修复。旧墙不自动移动，重新采样才采用新定义。
隔离输入 `build/release-inputs/fb67d06748d44f31b4d1a83c1a786196`。构建日志 `output/release-build-r26.log`；151 文件完整性通过 `output/ExcavatorLauncher-r26-integrity.json`；打包服务/游戏/Gateway 遥测与正常停止通过 `output/release-smoke-r26.json`。
源码/导出核验含新 gdshader、围墙脚本、control_input_hud、CAN、离地标尺和 NEO GLB：`output/release-components-r26.json`。未改用户配置或安装记录；未宣称实际渲染、WSLg 或真实 CAN 验收。电子围墙 PRD 保持 active。

## r25 全量分发（2026-11-16）

当前发行 `C:/code/launcher/dist/ExcavatorLauncher-r25`，下一版 r26；取代 r24 当前发行记录，旧包保留。
从当前工作区隔离导出游戏，并重建 Gateway/Web、Tauri custom-protocol 桌面、service 和 Adapter。Adapter 重建后与 r24 字节一致，其余四个 EXE 已变化。
本版包含电子围墙 v2（角度及世界固定前/上/下墙、实际工作装置轮廓、车底相对读数和独立安全余量）以及 SY135C 演示选用 sy135neo 外观、Gateway 保持 sy135 的映射。此前 r24 功能一并保留。
ICT 沿用 r17 三件套，construction/urban 使用现有 PCK。未修改用户配置或安装记录。
隔离输入 `build/release-inputs/cb409f9f0c4748d3bedc1117c2499bb9`；日志 `output/release-build-r25.log`。
`output/ExcavatorLauncher-r25-integrity.json`：151 文件哈希通过，无缺失/额外/不匹配。
`output/release-smoke-r25.json`：冻结服务、游戏→Gateway 遥测/高程、配置/诊断、停止和 Gateway 身份退出通过。
`output/release-components-r25.json`：组件哈希及围墙四脚本、CAN、离地标尺、NEO GLB 与导出输入一致。
未运行真实 CAN、WSLg 图形或原生桌面人工验收；电子围墙 PRD 保持 active，不因打包通过归档。

## r24 全量分发（2026-11-16）

当前发行 C:/code/launcher/dist/ExcavatorLauncher-r24，下一版 r25；取代 r23 当前发行记录，保留旧包。
从当前 dirty 工作区隔离导出游戏，重建 Gateway/Web、Tauri custom-protocol 桌面、service、Adapter；Adapter 重建后与 r23 哈希一致，其余四个 EXE 均已变化。
包含运行包/依赖安装按钮拆分、ESC 暂停持续 CAN、齿尖离地标尺和 NEO 铲斗四槽五齿外观。ICT 复用 r17 三件套；construction/urban 地图使用现有 PCK，无地图重建。
构建输入 build/release-inputs/a6cc4fe6dabc4409bb789ab48b91378e；构建日志 output/release-build-r24.log。
output/ExcavatorLauncher-r24-integrity.json：151 文件哈希通过，无缺失/额外文件；output/release-smoke-r24.json：冻结服务、游戏到 Gateway 遥测/高程、配置/诊断、停止和 Gateway 身份退出通过。
output/release-components-r24.json 保存组件差异；新增功能脚本和 NEO GLB 与隔离导出输入哈希一致。
未运行真实 CAN、WSLg 图形或原生桌面人工验收；不因此归档功能 PRD。现有用户配置与安装记录未修改。

