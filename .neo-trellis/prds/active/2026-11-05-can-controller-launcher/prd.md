# CAN 手柄接入与统一 Launcher

- ID: 2026-11-05-can-controller-launcher
- Status: active
- Revision: v1
- Confirmed: 2026-11-05，用户在完整 PRD v1 展示后回复“按照规划进行开发吧”，并授权整理 launcher 目录、建立根 Git 管理，adapter/replay 保持独立 Git 管理。
- Delivery evidence: implementation and offline/packaged checks delivered 2026-11-05; physical acceptance pending, PRD stays active.

## 目标与范围

Windows 桌面/工控机可迁移交付，通过 Tauri 2 + React Launcher 定位工具、识别硬件、监督启动，用 CAN 手柄操作 ExcavatorSim，并定位故障和重新连接。目标机需 PCAN 驱动及匹配硬件。

开发 launcher 根应用、继续开发独立 tools/can_adapter、增加 Godot CAN 接收/仲裁/映射，统一监督 ExcavatorSim、can_gateway、can_replay、can_adapter。启动自动探测 USB 模式，运行中用户发起重新检测。交付运行包、配置及说明。

不修改 can_replay 源码（可调用已有接口/参数或外部包装）；不做运行中自动模式重探测、CAN 轮式底盘驾驶、发动机/档位/灯光/喇叭/急停/先导仿真功能或联锁、新推土铲/破碎锤、跨平台交付、自动更新或远程控制。其余开关仅诊断。

## 架构与管理权

CAN → adapter（接收/解码/有效性/归一化）→ loopback UDP → Godot CAN 输入源 → 输入仲裁 → 语义动作/InputMap → 仿真。Launcher 不中转实时输入；adapter 独立结构化监控避免与 Godot 争用接收端口。

输出链保留 Godot → gateway → PC001 TCP → replay → 外部 CAN。Launcher 负责路径、探测、进程、状态、日志。Gateway 只增加外部管理所需最小接口。Launcher 模式游戏不得自行启动/杀死/重启 gateway；直接启动游戏保留旧行为。实例身份建立管理权，不能只凭进程名/端口接管。

## 控制映射

左摇杆 X 回转、Y 斗杆；右摇杆 X 铲斗、Y 动臂；左右脚踏各控制对应履带。左辅助滚轮默认倾斜，swing_selected 改为偏摆；右辅助滚轮默认旋转，second_boom_selected 改为双节臂。

基础四轴和辅助轴可同时工作。用途切换需对应滚轮回中。选择信号失效/过期禁用该滚轮。机型/附件不支持时不输出且显示原因。Godot 支持辅助轴功能分配、反向和死区，持久化。机型/附件切换重新校验并回中。轴方向以现有游戏语义和实物验证为准。

轮式机型 CAN 支持工作装置及双节臂，左右履带脚踏无效；底盘键盘/普通手柄驾驶，不支持两个输入源同时分别控制底盘/工作装置。SY135 为基础代表；偏摆、双节臂、倾斜旋转各在适用机型/附件验证。

## 自动输入仲裁

键盘、普通手柄、CAN 默认自动切换，可手动锁定；同一时刻一个运动源。当前源有运动指令时不可抢占。当前源中立后，候选先观察到中立、再有明确新操作才接管；噪声/心跳/静态开关/鼠标/菜单不触发。同时请求采用稳定确定规则。切换清除旧状态。CAN 断开释放，恢复必须中立再操作。菜单/暂停/失焦阻断运动，恢复回中。锁定 CAN 失效保持锁定不可用。界面显示来源/模式/等待中立原因，键鼠菜单始终可用。撤销指令不强行消除物理惯性。

## IPC

沿用 100Hz UDP 全量快照、版本/session/sequence/connected/stale/invalid。Godot 校验结构/类型/范围/有限数，拒绝重复/乱序及退役会话，消费最新有效状态；本地收包时间超时，缺失/过期/无效字段释放，退出/场景/接收关闭清理。默认 200ms 断流超时后下一输入更新撤销，不承诺主线程停顿仍准时。无需可靠按钮事件通道；选择按持续状态，其余诊断。

## Launcher

完整 CAN 联调与纯仿真两种模式。纯仿真无硬件可用，不主动启动硬件 relay/adapter。路径自动发现+手动选择+检查+持久化；优先相对路径，允许绝对路径；开发支持解释器/脚本，分发优先打包程序。

启动顺序：检查程序/资源/驱动/端口 → 确认候选通道可探测 → adapter detect → 释放探测连接 → 固定句柄 adapter → gateway 就绪 → 对应模式 relay → 外部管理 Godot 就绪及输入状态。手柄 0x53=mode1、0x51=mode2；双匹配/无匹配/无法检查失败，不猜模式。失败显示步骤/操作，清理本次失败启动的子进程。

单实例；外部占用只提示，不终止/接管。停止仅自己的进程，先正常退出后有界强制终止。关闭 Launcher 停会话，不做托盘。游戏正常退出停其余；崩溃不自动重开，保留日志。adapter/gateway/relay 异常默认每组件60秒最多重试3次；不重新推断模式，超限人工处理。

重新检测：暂停游戏并释放 CAN → 停相关硬件链并释放候选 → 探测并重建 → 显示结果，用户恢复游戏并手柄回中。失败保持暂停/不可用，不继续未经核实旧映射。

## 健康与诊断

显示路径、组件阶段（未启动/启动中/就绪/降级/重试/失败）、adapter 句柄/模式/新鲜度/轴与失效、Godot 就绪/收包/当前源/门控、gateway 遥测/PC001、relay 可观测连接/发送。存活/TCP连接/API发送成功不等于外设收到，无法观测显示未知。游戏暂停不把预期遥测停止误判崩溃。分组件日志查看/复制/有容量限制的诊断导出。

## 验收与证据

| ID | 条件 | Evidence |
|---|---|---|
| AC-1 | 非当前仓库绝对路径运行，自动/手动路径及持久化 | passed offline: root config/relocation tests + packaged release smoke; second physical Windows machine unrun |
| AC-2 | 两模式识别/relay 参数正确，歧义/静默/占用不猜 | adapter + supervisor mock tests passed; physical mode1/mode2 pending AC-15 |
| AC-3 | 按就绪启动，失败原因明确且无启动遗留 | passed mock-process integration; actual pure-simulation packaged startup passed |
| AC-4 | 基础四轴/左右履带方向幅值回中与同时操作 | Godot input regression passed; physical direction/full-range pending AC-15 |
| AC-5 | 偏摆/双节/倾斜/旋转适用配置可用，切换回中，不支持不误动 | Godot auxiliary/consumer tests passed; physical operation pending AC-15 |
| AC-6 | 轮式工作装置/双节臂可用，履带脚踏不驱动轮式底盘 | Godot wheel exclusion + local axes tests passed; physical operation pending AC-15 |
| AC-7 | 三源自动切换、防噪声/保持接管，锁定有效 | source arbitration/neutral/held-input tests passed; feel acceptance pending |
| AC-8 | 断流/字段失效/乱序/重复/重启不留旧指令 | passed malformed/session/stale/real UDP/backlog regression, adapter release tests |
| AC-9 | 菜单/暂停/失焦/机型附件切换清理与恢复门控 | input/router/menu regressions passed incl same-capability attachment and native assist navigation |
| AC-10 | 手动重探测模式恢复，失败保持暂停/不可用 | actual mock subprocess mode1→mode2 + pause failure tests passed; real USB pending |
| AC-11 | 外部/直接启动兼容，无重复管理 gateway | launcher_session + gateway_restart_ui passed; exported game showed no child processes in simulation |
| AC-12 | 健康分层/未知状态准确，日志可导出 | supervisor/web tests and packaged diagnostic export passed; native launcher overview/config inspected |
| AC-13 | 停止/退出/崩溃/重试上限正确，不杀无关进程 | Windows Job descendants/foreign process tests, retry/cancel tests, Rust RPC timeout/EOF test passed |
| AC-14 | 无硬件纯仿真可用，键盘/普通手柄主要操作不回归 | actual packaged headless simulation passed; pad_layer/control_hud/operator_ui regressions passed; physical pad/visual acceptance pending |
| AC-15 | 两种真实 USB 模式实物验证方向/全行程/辅助/断线恢复 | pending, user/hardware-dependent |

交付 Launcher/adapter 运行组件、更新后的游戏、必要配置、安装配置启动故障说明；replay 源码不变，记录依赖版本/文件。自动化、离线回放、进程集成不能替代实物验收。全部条件满足后归档。

## 决策、授权与实施记录

范围已确认；阈值、模块组织、打包细节委托开发选择。2026-11-05 用户另授权合理整理 launcher 目录、建立根 Git，保留 adapter/replay 独立仓库；不得覆盖其既有未提交修改或跟踪目录链接目标。

Implementation delivered; physical acceptance pending. Do not archive yet.

### Delivery evidence (2026-11-05)

- User follow-up: include maps in runtime distribution. Implemented `runtime/game/maps/construction.pck` and `urban.pck` preserving executable-relative lookup. Latest bundle supersedes r2: `C:/code/launcher/dist/ExcavatorLauncher-20261105-r3/ExcavatorLauncher.exe`. Assembly requires both packs, accepts explicit map source, hashes them in manifest. Actual pack mount/resource existence checks passed for both; whole-bundle offline smoke passed (`C:/code/launcher/output/release-smoke-r3.json`). Visual map acceptance remains separate.

- Portable bundle: `C:/code/launcher/dist/ExcavatorLauncher-20261105-r2/ExcavatorLauncher.exe`; copy whole directory with runtime. All four runtime programs included, no target Python requirement. `build-manifest.json` hashes components and records independent repo provenance.
- Launcher root Git initialized, baseline commit `7acfd0a`; tools/can_adapter and tools/can_replay excluded with own .git retained. Replay pre-existing status unchanged; no replay source edits. Source folders apps/launcher, launcher_core, scripts, tests, docs; local junctions remain excluded.
- Launcher Python 26 tests passed (24 supervisor/config/process-tree + 2 wrapper). Adapter 50 tests +23 subtests passed. Gateway Web 13 tests passed. Rust private RPC subprocess test passed including eight-second hang bound; Tauri release build and frontend TypeScript/Vite passed.
- Godot tests passed: can_input_router_test, pad_layer_input_test, control_input_hud_test, operator_ui_test, launcher_session_test, gateway_restart_ui_test. Focused follow-up tests cover UDP backlog discard, same-capability attachment rearm and assist-menu native navigation while CAN owns motion.
- Final exported game SHA256 `F509D807F84985D41B3223C0FA82E00182C77D878E6DF1F26D7F9F819B54B682`; embedded PCK and Terrain3D release DLL. `output/launcher/packaged-game-smoke.json` in ExcavatorSim: ready in 2.413s, graceful shutdown exit0, no observed child processes. Existing UID fallback/deprecated interpolation warnings, no script errors.
- Launcher `output/release-smoke.json`: actual frozen supervisor + packaged game lifecycle, relative paths/config persistence, diagnostic ZIP, clean stop; actual packaged Gateway session status and scoped HTTP shutdown exit0, no hardware opened. Launched from unrelated temporary working directory with isolated config/ports.
- Native Tauri window observed through desktop UI: Chinese overview and all four discovered runtime paths; configuration tab usable; window closed cleanly. No actual PCAN connection, no second-machine or physical operation acceptance claimed.
- Cross-module docs: `docs/launcher-integration.md`, `.neo-trellis/modules/godot-client/can-controller.md`, launcher `docs/USER_GUIDE.md`, adapter `docs/SUPERVISION.md`.
- Packaging correction: Windows frozen sidecar stdout can use a legacy codepage without environment overrides; service explicitly configures UTF-8 for its private JSON RPC. r2 release smoke passes without relying on caller PYTHONIOENCODING.
