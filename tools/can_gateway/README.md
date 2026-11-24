# CAN Telemetry Gateway

把 ExcavatorSim 的机器姿态编码为 SY135 / SY80U / SY155W CAN 帧，通过 PC001 TCP、
SocketCAN 或 CSV 输出。

## Model-aware telemetry

The product uses [producer session v1](../../docs/can-producer-session.md) when
Gateway advertises support, wrapping the unchanged packets with a registered
process identity. This isolates restarts and old queued traffic. Legacy Gateways
remain supported with an explicit diagnostic and require a joint game/Gateway
restart. The telemetry payload remains CTN1 version 2 (unchanged 176-byte size): the
header's former reserved uint16 identifies SY135=1 or SY80U=2. Control and
heartbeat packets remain version 1. Legacy telemetry v1 uses `--model`.
Unsupported product models do not publish mislabeled CAN telemetry.

Switching between SY135 and SY80U replaces the projection, DBC catalog,
console definitions and frame scheduler. The old PC001 session is closed and
its queued frames discarded; the listener reopens on the same port and requires
a fresh client handshake. Pending SocketCAN frames and custom schedules are retired. Standalone console storage is isolated per model.
Both updated client source and gateway are required for automatic switching.

SY155W uses model ID 3 and CTN1 v3 (204 bytes): the first five body records
retain their order, followed by the second boom quaternion/origin and the
existing five-float tail. Other models retain v1/v2 compatibility. Switching
to/from SY155W follows the same PC001 reconnect and state isolation policy.

SY135 (135RT, including NEO) and SY155W now share the owner-supplied
`resources/dbc/standard_rt/can1.standard_rt.dbc`, `can3.standard_rt.dbc`,
and `can4.standard_rt.dbc` (2026-10-29). Files are retained byte-for-byte and
SHA256-checked at startup. The supplied README is stored alongside them.
The former generated `sy155w` catalog, `sy135c_rt_reference` snapshots and
their generator have been removed; their history is available in Git.
Active catalogs are organized under `standard_rt/`, `sy80u/` and `legacy/`;
see [the DBC directory guide](resources/dbc/README.md). Legacy SY205/fallback
protocol files retain their historical `sy135c` filenames under `legacy/`.

IMUs use extended frames, DLC8, can3→ch3. Main body/boom/arm/bucket IMUs put
signed Pitch at bit0 and signed Roll at bit16; second-boom `0x18F40000` puts
Roll at bit0 and Pitch at bit16. All angles scale by0.01deg; signed R/P have
zero offset, Yaw is unsigned, and zero angles are valid. DBC signal names own
this difference: never use one raw slot order for all five sensors.

SY135/NEO and SY155W target the current GuideSystem `standard_rt` inverted body
mount (verified against the local GuideSystem source, 2026-11-16). The receiver
parses DBC values directly, then maps body pitch to `wrap(raw_pitch + 180)` and
roll to `-raw_roll`. For pre-mount calibrated targets P/R, Gateway therefore
sends DBC pitch `wrap(P - 180)` and roll `-R`. With zero calibration and a level
body, pitch is -180 degrees; with persisted calibration it is near that value.
This supersedes the old body-pitch-only negation. Compensation is applied only
at frame assembly, including unprofiled SY135; component IMUs, yaw, SY80U,
internal elevation/antenna projection and literal console DBC values are unchanged.
Use this Gateway with the updated receiver; older pitch-negating receivers are
not compatible with the new body frames. Upright SY200CDM4A/SY550C2I4KH are not
Gateway profiles and must not be treated as aliases of SY135.

RT GNSS uses `0x09F80230` for computed equipment heading (radians, including at
rest) and speed. `0x09F80530` carries the DBC's51-byte big-endian position payload
in eight classic-CAN frames: `[01,33,data0..5]`, then sequences02..08 with seven
bytes each; the last contains three bytes and fourFF padding bytes. Sequence
bytes have no transfer-ID bits. The DBC's64-byte length describes a virtual
zero-padded decoding buffer, not CAN-FD output. Both use the existing can4→ch2
transport mapping. SocketCAN coalesces whole transfers; PC001 admits all eight
fragments atomically. SocketCAN finishes a bounded eight-frame group once started
(up to seven frames beyond the requested service budget), drops its remainder on
congestion, and resumes with a new first fragment. Ordinary-frame budgets stay unchanged.
The RT catalog has no slew/old A000..A900 frames, so SY135/SY155W emit neither. Travel pressure `0x256` is now encoded
from CAN1 DBC on ch0; CAN3/CAN4 remain ch3/ch2. No angular-rate/acceleration or RTCM correction
measurements are fabricated; those DBC entries remain available to the console.

`--model sy155w` selects `builtin:qml-sy155w-ground-truth` and editable
`config/calibration_sy155w.toml`. Its calibration is the user-supplied `155wcalibration.toml` (2026-10-29),
including `m_lFQ2=2.5294` and `pitch_arm2=0`.
The loader also accepts the historical `pitch_boom2` spelling as an alias.
This is a sender extension based on the requested SY135 convention; receiving
software must recognize the extra IMU and two-boom chain. No receiver is modified.

| Signal | Godot source | Receiver convention / projection | CAN ID |
|---|---|---|---|
| Body | upper world transform | existing SY135 body axis/calibration inverse | 0x18F00000 |
| Boom | upper → boom | calibrated first-boom elevation | 0x18F10000 |
| Second boom | boom → boom_fold | cumulative boom + fold elevation | 0x18F40000 |
| Arm | boom_fold → arm | SY135 arm zero, relative to second boom | 0x18F20000 |
| Bucket | arm → bucket | SY135 four-bar inverse, default GB12 tip-ray reference | 0x18F30000 |

The bucket alignment covers the default neutral XTR13/GB12 attachment geometry.

Calibrated profiles use the same world basis for position and orientation:
Godot `(X,Y,Z)` becomes ENU `(X,-Z,Y)`, with rotation `C * R * C^T`.
ICT local working +Y therefore follows Godot local -Z. The receiver's
`Sol_axis2` convention requires calibrated heading 270 degrees at Godot
identity, not zero. The former orientation-only 90-degree alignment was
removed to fix sideways travel; antenna offsets are rotated consistently.
Restart an updated Gateway to adopt the fix, keeping its calibration matched
to ICT. This source change does not update already deployed executables.

Independent tiltrotator motion/tool changes are not represented by this five-IMU
protocol. Angle parity does not imply receiver link lengths or tooth positions
match the simulator. Receiver GUI acceptance remains separate from wire tests.

SY80U uses signed IMU axes with 0.01-degree scale and no 180-degree offset,
two-byte slew frames, and the additional `0x18FF3E00` boom-side-swing frame.
The approved DBCs live in `resources/dbc/sy80u`; never merge them into the
SY135 directory because identical frame IDs have different layouts.

`--model sy135` and `--model sy80u` default to their corresponding built-in QML
profiles. The shipped SY80U calibration is a snapshot of
`C:/code/x86-linux-debug/database/calibration.toml` on 2026-09-28. GuideSystem
with `ICT_MACHINE_MODEL=SY80U` loads that existing file over its factory defaults. The mapper reverses the SY80 parser's signed
angles, the extra body-axis remap, common calibrated linkage and QML rotations.
The parser's all-zero IMU sentinel is avoided with a 0.01-degree yaw value only
when all three quantized axes are zero; displayed heading comes from RTK.

Parity covers body and joint orientations and movement directions under that
calibration. The existing runtime calibration still specifies CF/FQ/QV lengths
4.6543/2.5294/1.1927 m, whereas the simulator SY80U uses 3.52/2.05/0.972 m;
CAN angles cannot change the receiver's configured lengths or mesh geometry.
If the receiver calibration changes, replace the corresponding file in `config`
and restart the gateway. No calibration hash update is needed. Uncalibrated
factory SY80 linkage parameters cannot represent the simulator's neutral bucket
angle; the gateway never silently substitutes them.

```
ExcavatorSim (CanTelemetryBridge autoload)          Python gateway（独立进程）
  游戏面板 [CAN 输出] 按钮 ──控制包 CTNC──►          RECORD_START/STOP 分段写 CSV
  遥测流(50Hz, UDP :29764) ───────────────────►      编码器 → output/can_gateway/*.csv
  心跳监听(:29765) ◄────────心跳 CTNK─────────       flags.bit0=recording
游戏启动时自动 spawn python；失败/心跳超时 → 面板显示 offline。
headless（测试/CI）不自动 spawn，测试显式调 spawn_gateway()。
```

## 标定文件（启动时读取）

源码运行时从 `tools/can_gateway/config/` 读取；分发包从 `gateway.exe`（Linux 为
`gateway`）同级的 `config/` 读取，不受启动工作目录影响。分发时默认包含：

- `config/calibration_sy135.toml`：SY135 / SY135 NEO。
- `config/calibration_sy155w.toml`：SY155W，额外包含 `imu_component.pitch_arm2`（兼容旧名 `pitch_boom2`）。
- `config/calibration_sy80u.toml`：SY80U。

各机型随包文件采用新版 GuideSystem 标定格式，并保留各自已有标定值；
`assets/calibration/calibration.toml` 是历史参考快照，不再作为当前字段集合的依据。
`[machine].excavatorType` 分别为 SY135=1、SY80U=2、SY155W=3；存在时必须与
选用 profile 匹配，旧文件缺少 `[machine]` 时继续由 profile 指定机型。
新增 `length.m_lFQ2`、`imu_car.swing` 和 `imu_component.pitch_arm2`。
旧 `pitch_boom2` 仍可读取；两个名称同时存在时必须相等。普通机型的第二段长度为 0。
SY155W 已采用用户提供的标定文件，`m_lFQ2 = 2.5294`，替代之前的零值占位；
Gateway 从姿态计算角度，不使用该长度。该参数不代表双节臂高程几何映射已经验证。
`imu_car.swing` 被解析并保存；当前接收端补偿公式尚未验证，SY80U 非零值会明确拒绝加载，零值保持既有角度输出。
传感器标定状态为元数据，不影响姿态投影，传感器协议仍由机型决定。

可直接替换对应机型文件，或修改内部参数，然后重启 Gateway 生效；运行中不监听
文件变化，也无需更新 SHA-256。使用 GuideSystem `calibration.toml` 相同的
`[angle]`、`[imu_car]`、`[imu_component]`、`[length]`、`[offset]` 表结构，角度为度，
长度/偏移为米，支持 UTF-8（含 BOM），额外字段会忽略。请使用与接收端、机型匹配的
标定值；缺文件、缺必需字段、非有限数值或非正主连杆长度或负的第二段长度会拒绝启动，不回退到内嵌默认值。

`--qml-calibration PATH` 可显式覆盖默认标定路径。自定义 `--compat-profile PATH`
中的 `calibration_file` 仍相对该 profile 所在目录解析。启动日志会显示实际读取路径。
DBC 协议文件校验和分发来源清单不变。

## 用法

```powershell
# 游戏 + 面板按钮即完整流程：点 [CAN 输出] 开始录制，再点停止。
# CSV 落在 <仓库根>/output/can_gateway/can_telemetry_<时间戳>.csv

# 单独手动运行 gateway（调试）
python tools/can_gateway/gateway.py --out output/can_gateway

# Web 后台默认仅监听本机 127.0.0.1:29777；独立启动时可自动打开浏览器
python tools/can_gateway/gateway.py --open-browser

# 按 QML 只读代码语义投影 SY135 CAN（产品默认配置）
python tools/can_gateway/gateway.py --model sy135 `
  --compat-profile builtin:qml-sy135-ground-truth `
  --out output/can_gateway

# 冒烟（无需游戏，自注入合成包）
python tools/can_gateway/gateway.py --smoke --max-rows 40

# 测试
python -m unittest discover -s tools/can_gateway/tests   # 协议/编码器金样本
Godot: tests/can_gateway_e2e_test.gd                     # 进程监督+录制全链路
```

参数：`--port`、`--mode {standalone,godot-managed}`、`--web-port`、
`--open-browser`、`--imu-hz/--slew-hz/--rtk-hz/--travel-hz`、
`--rtk-byteorder little`、`--dbc-dir DIR`（可重复）、
`--compat-profile PATH|builtin:qml-sy135-ground-truth`、
`--qml-calibration PATH`、`--sink {csv,socketcan,vcan,tcp}`（两平台默认 tcp）、
`--interface can0`。`vcan` / `--setup-vcan` 仅保留为开发兼容入口。

## Web CAN 后台

Gateway 启动后访问 `http://127.0.0.1:29777`。Web 服务固定只绑定本机；
Godot 以 `--mode godot-managed` 拉起时，持续遥测 ID 默认使用“仿真”权威；用户可在
当前会话逐 ID 临时切换为“关闭”或“自定义”，重启后恢复默认仿真。即使 TCP listener
已就绪但 PC001 尚未握手或暂时断连，逐 ID authority 仍保持可编辑；离线帧由 TCP sink
丢弃且不在重连后重放。托管模式仍拒绝
传输重配、DBC reload、全局 arm 和配置导入/导出。独立启动（默认 `standalone`）时，
Windows 与 Linux 页面都可重配当前 PC001 TCP 服务端；只有显式 SocketCAN
低延时模式才提供二次确认后的 `can0` 重启。

主表按 CAN ID 展示最近一次成功 transport-egress payload、目标频率、最近 10 次成功
egress 平均得到的实际频率和实时新鲜度；这里的 egress 是本地 SocketCAN `send()` 或
TCP `sendall()` 成功，不表示物理 CAN ACK。展开行显示该真实 payload 对应的物理量。
编辑窗口支持物理值与 exact-DLC payload 双向预览，`1..100 Hz` 整数频率和显式保存。
DBC 报文继续使用 strict codec；回转 `0x18FFF000` 由新版 CAN3 DBC 编码。
仅行走 `0x256` 和 timed CAN `0x18FFF100` 位于 DBC 外。timed row 进入同一三态控制：
仿真权威下仍由原 CTNC 命令触发固定 50 Hz、10 秒 burst，自定义权威下则按页面
保存的 payload 与整数频率连续发送。

独立模式保存逐 ID 的关闭/自定义选择、payload 和频率到 `can-console.json`，但全局
“开始自定义发送”永不持久化，进程重启不会自动发包。页面可导入/导出完整、带 catalog
fingerprint 的 `excavatorsim-can-console` JSON；它不包含 TCP endpoint、can0、主题、arm
状态或实时统计。主题偏好只保存在浏览器 `localStorage`。页面估算总线负载率并在负载
较高时告警，但不会阻止发送。

默认按机型扫描随包 `resources/dbc/<协议目录>` 与可执行文件相邻的
`dbc/<协议目录>`：SY135/NEO、SY155W 使用 `standard_rt`，SY80U 使用
`sy80u`，SY205 等旧协议使用 `legacy`。额外目录可重复传入 `--dbc-dir DIR`。
内嵌与外置文件内容完全一致时会静默合并为一份 DBC，但保留全部来源路径；
文件优先按 UTF-8（含 BOM）严格解码，仅在失败时用 CP1252 兼容解码并显示提示。

## Linux / SocketCAN 低延时模式（显式启用、暂时停止维护）

Linux 默认与 Windows 一样启动 PC001 TCP Server，不会检查、配置或打开 `can0`。
只有显式运行 `--sink socketcan --interface can0` 时，Gateway 才会在启动时检查物理
`can0`：已满足 250 kbit/s、
`restart-ms=100`、`txqueuelen=10` 且状态可用时直接绑定；否则通过受限
helper 自动配置并复核。CAN 帧构造和 CSV 录制不受此流程影响。

物理发送采用非阻塞、按 CAN ID 合并的有界 latest-value 队列。USB-CAN
拥塞时允许丢弃已过时的物理遥测帧并保持 ICT 在线；CSV 仍记录全部逻辑帧。
Web 状态页会显示 submitted、sent、拥塞丢弃、合并与终端错误统计。

root helper 使用 `/run/excavatorsim/can0.lock` 串行化完整配置事务。父级 `/run`
必须是 root 所有的真实目录，但兼容目标机的 group/other 可写模式；专属
`/run/excavatorsim` 目录仍必须是 `root:root 0700`，锁文件仍必须是
`root:root 0600` 的单链接普通文件。不安全的既有专属目录、文件或符号链接会在
任何 `ip link set` 前以稳定的 `CAN0_SETUP_FAILED` 拒绝，不会被 helper 自动删除、
改权或接管。若目标机 `/run` 可由普通用户写入且无 sticky-bit 保护，普通用户仍可能
通过反复预占条目造成拒绝服务，但不能借此重定向 helper 的 root 操作。

```bash
# WSL/Linux 出包（gateway + 固定 can0 helper + 安装脚本）
cd tools/can_gateway && ./dist_linux.sh        # 优先 uv，缺 uv 时回退 venv+pip

# 目标机安装阶段：管理员只执行一次；默认授权给 sudo 的原始调用用户
cd godot/dist/linux/can_gateway
sudo ./install_can0_helper.sh                   # 也可显式追加运行游戏的用户名

# 仅显式低延时模式需要安装 helper；默认 TCP 模式不需要 sudo
# 卸载授权（不 down/delete can0，不卸载驱动）
sudo ./uninstall_can0_helper.sh
```

目标机必须已连接 USB-CAN，并由驱动创建 `can0`；helper 不创建设备也不安装
驱动。运行时只调用固定命令
`sudo -n /usr/local/libexec/excavatorsim/can0-setup-helper`，不会在后台等待密码。
缺设备、缺 helper/授权、配置、bind 或 send 失败会回传到游戏 UI。

WSL2 通常没有真实 `can0`，只能用于构建和无硬件测试。构建机 glibc 需不高于目标机。

## 正式发布构建

只重新构建 CAN Gateway 时，从仓库根目录运行 Gateway 专用构建器：

```powershell
.\tools\build_gateway_dist.ps1
```

该入口更新 Windows 独立包 `dist/can_gateway` 和 Linux 游戏旁的
`godot/dist/linux/can_gateway`，不会重新导出 Godot 可执行文件。Linux 客户端启动时
自动查找自身目录下的 `can_gateway/gateway`，不依赖启动时的工作目录，也无需目标机安装 Python。它在 Windows 上只构建一次 Web bundle，Windows/Linux PyInstaller 都复用
该 bundle；前端依赖按 `package.json`、`package-lock.json`、Node 与 npm 版本缓存，
未变化时跳过耗时的 `npm ci`。Linux 构建环境保存在 WSL 的
`$HOME/.cache/excavatorsim/can-gateway-build`，避免反复跨 `/mnt/e` 安装依赖。

```powershell
# 只构建一个平台
.\tools\build_gateway_dist.ps1 -Platform windows
.\tools\build_gateway_dist.ps1 -Platform linux

# package-lock、Node 或依赖状态变化后强制干净安装
.\tools\build_gateway_dist.ps1 -RefreshWebDependencies

# 正式发布时要求源码与生成的 Web bundle 均已提交
.\tools\build_gateway_dist.ps1 -RequireClean

# 只查看计划，不执行构建
.\tools\build_gateway_dist.ps1 -PlanOnly
```

默认执行打包后二进制 smoke、脚本语法检查、包布局检查和 manifest 生成；Windows
smoke 会实际启动冻结程序并验证 Web 首页、状态 API、静态资源及相邻 DBC 加载，
并在临时副本中分别修改三个机型标定、重启验证实际 CAN 帧变化。验证
通过后再以同盘改名方式整体替换所选正式目录；旧包里的运行输出会先保存到
`output/release-build-residue`。`-SkipSmoke` 仅用于明确不需要验收的临时构建。

需要同时导出 Godot 产品时，运行完整统一构建器；它会重建 Windows/Linux Gateway、
导出两个 Godot 平台、把 Gateway 同步到可执行文件旁，并补齐许可证与构建来源清单：

```powershell
.\tools\build_release_dist.ps1
```

最终平台包位于 `godot/dist/windows` 与 `godot/dist/linux`。每个平台包和 Gateway 子目录都包含 `build-manifest.json`；清单记录 Git commit、构建时
工作树是否有未提交内容、软件版本，以及包内每个文件的大小和原始字节 SHA-256。
Linux 正式交付请使用 `godot/dist/ExcavatorSim-linux-x86_64.tar.gz`，该归档显式
保留游戏、Gateway、can0 helper 与安装脚本的 POSIX 执行权限。构建器若发现
旧包目录中的运行日志，会将其移到 `output/release-build-residue`，不会发布或删除。
正式发布前应先提交计划纳入发布的源码，使 `git_tree_dirty` 为 `false`。

## Windows / Linux PC001 TCP（默认 ICT 传输）

两平台默认均使用 PC001 TCP transport（Windows 接收端已迁移到 can_adapter）：
gateway 作 **TCP 服务端**（默认 `0.0.0.0:5678`），ICT 侧运行现成的
`socket_client_to_vcan.sh` 桥接到 vcan——**对端零改动**。

```
ExcavatorSim gateway.exe (--sink tcp)          ICT 侧 (LinuxPC)
  TCP :5678 服务端                               socket_bridge.py 客户端
  ── "who" ────────────────────────────────►     回 "PC001"
  ◄─ [u16 count] + count×[can_frame16B+i32 channel] ──► 写入 vcan0
```

- 游戏 AdvancedPanel 的 **Gateway TCP 地址 / 端口** 输入框配置监听地址
  （兼容性持久化路径仍为 `user://ict_config.cfg`，spawn 时经 argv 注入）。
  **启动/重启 Gateway** 只管理当前 Godot 实例创建的 Gateway 子进程；PC001 是否
  已握手由旁边的独立状态灯显示。
- 手动运行：`gateway[.exe] --sink tcp --tcp-host 0.0.0.0 --tcp-port 5678`
- 对端：Windows 本机在 adapter 仓库执行 `python -m can_adapter output --output-mode mode1 --pc001-port 5678`（先确认 USB 接线模式）

本机开发测试可使用仓库内独立的 PySide6 监视器，无需安装正式 PC001 对端：

```powershell
cd tools/pc001_test_client
uv run --python 3.12 python -m pc001_test_client
```

它默认连接 `127.0.0.1:5678`，显示每帧 CAN ID、EFF/SFF、DLC、payload、
channel、实际接收频率和新鲜度。该工具只接收，不参与 Gateway/Godot 正式发行。
- 未完成 PC001 握手、队列已满或断线时帧会被丢弃并计数；断线自动重等连接，
  旧会话帧不会重放给新客户端。
- 批帧 ≤100 帧（MAX_BATCH_FRAMES），握手超时 10s，语义与参考实现一致。
- CSV 的 `CAN通道` 与 PC001 frame 尾部 i32 使用同一映射：CAN3 DBC 和
  `0x18FFF100` 为 `ch3`/3，CAN4 DBC 为 `ch2`/2，`0x256` 为 `ch0`/0。

## 关键约定

- **随包 CAN3/CAN4 的全部 30 个报文（含 `0x18FFF000`）编码权威 = 批准 DBC**。
  Godot 遥测与 Web 编辑值都调用同一个 hash 绑定的 strict `cantools` codec；
  per-ID authority gate 保证同一 ID 不会交错使用仿真和自定义来源。
- A800 的 `VelE/VelN/VelU/Vel` 现在和 DBC 一致，固定为小端；QML profile
  不再保留历史的大端例外。其余 RTK/IMU 帧经 differential tests 保持原字节。
- Web operator catalog 在启动或显式 reload 时扫描随包 `resources/dbc`、
  gateway 可执行文件相邻 `dbc/` 下当前协议的子目录，以及 `--dbc-dir`
  指定目录的直属 `.dbc` 文件。reload
  会重建 Web 统一控制台并保持自定义发送未启动；不会替换 Godot 使用的 hash
  绑定 protocol catalog。回转状态与左右行走压力是整数字段，输入小数会被拒绝，
  不会静默截断。
- 瑞芬 IMU：slot=count×0.01−180°；count 三连零 = 无效标记 → 编码器钳位 ≥1。
  parser 安装重映射 roll=s1/pitch=−s0/yaw=s2，在 `conventions.MachineState.
  sensor_slots` 反演。
- **姿态轴系（Y-up）**：Godot 世界 Y-up，姿态按 Ry(yaw)·Rx(pitch)·Rz(roll) 分解
  （先航向、后段仰角、后横滚）。符号契约：解析 pitch = −(臂杆段方向绝对仰角)，
  抬高为负（真机金样本语义，下游按 pitch 差分重建关节角）。
  旧 Z-up ZYX 分解已废弃（曾把抬臂错送 roll 通道、回转 ±90° 万向节奇异）。
- **IMU 零位安装角补偿**：仿真 link frame ≠ 臂杆钢面 IMU。`conventions.
  IMU_MOUNT_COMPENSATION_DEG` 按模型补偿：
  - sy205：rest 帧单位阵，段几何烘焙——boom −47.65 / arm +101.79（下游极角
    约定，肘部偏离伸直 30.58°）/ bucket 待实测定
    （出处：pivot_contract 铰点 C/F/Q）
  - sy135：段几何全水平，rest_transforms 含 X 轴旋转（+35/−55/−75）→
    boom +35 / arm −55 / bucket −75
  该表与下游 calibration.toml 现值（pitch_error_IMU_Boom=0.4713 等）**成套**；
  下游零改动即可渲染正确 rest 形状（Sensor2Ang 复刻测试锁定）。模型经
  `--model`/bridge spawn argv 选择，默认 sy135。
  这张表仅属于 legacy 无 profile 路径；QML compatibility profile 使用实际
  相邻 link 中性旋转（swing 0 / boom +35 / arm -90 / bucket -50）并反演完整
  `ProtocolParser → GuidancePeriodicService → lib_kin` 调用链，不能混用两套零位。
- 行走压力 0x256：无符号 u16 先导压力（kg，合法域 0~50），≥8 判移动 →
  行走发 +9（幅值恒正，**本帧不表达方向**），静止发 0。
- 轴系/安装标定集中在 `conventions.py`（ORIGIN_*、MOUNTING 相关纯数据），
  实机校准改表不动码。

## 文件

- `gateway.py` — 收包循环 + 帧率调度 + 冒烟模式 + sink 分派（CSV/SocketCAN/TCP）
- `conventions.py` — 包解析 / 四元数→ZYX 欧拉 / ENU→大地坐标 / 行走语义
- `calibration.py` — 独立标定层：GuideSystem 同构 `CalibrationParams` + TOML 加载 + 全部标定量变换
- `qml_profile.py` / `qml_compat.py` — 严格 profile 加载与 QML 数学逆投影（标定量一律经 `calibration`）
- `resources/` — QML 映射 profile、获批 DBC 与 Web 静态资源
- `config/` — 按机型区分的可编辑 GuideSystem 格式标定 TOML，启动时读取
- `csv_writer.py` — CANape CSV 方言（UTF-8-sig，被对方 read_can_csv 消费）
- `sinks.py` — FrameSink 抽象：CsvFrameSink / SocketCanSink（AF_CAN 直发）
- `can0_setup.py` / `can0_setup_helper.py` — 固定 can0 就绪检查与受限配置事务
- `pc001_sink.py` — PC001 TCP 服务端 sink（Windows ICT，字节兼容 dev_arch 桥）
- `vcan_setup.py` — 仅开发兼容的 vcan 接口检测/自动创建
- `dist_linux.sh` — 打包 Gateway、固定 helper 与安装/卸载脚本
- `encoders/` — ruifen_imu / dxg_slew / sinan_rtk / travel_pilot
- `tests/` — 金样本往返（实采 24 行×15 ID）+ 合成扫描 + 语义断言 +
  对方解析器兼容冒烟；`extract_golden.py` 一键重建夹具

### 已导出 Linux 客户端时更新 Gateway 和压缩

在 Windows 仓库根目录运行（WSL 中执行 Linux PyInstaller）：

```powershell
.\tools\build_gateway_dist.ps1 -Platform linux
wsl bash tools/package_linux_release.sh godot/dist/linux godot/dist/ExcavatorSim-linux-x86_64.tar.gz
```

第二步归档已有客户端，不重新导出游戏；需要当前游戏代码时先在 Godot 导出 Linux，
或运行完整发布构建器。地图包如需随包交付，放在 `godot/dist/linux/maps/`。
发行目录应只包含交付文件，旧 zip、日志和 `can_gateway_linux` 旧目录应移出后再归档。
解压后的关键结构是：

```text
ExcavatorSim/
  ExcavatorSim.sh
  ExcavatorSim.x86_64
  libterrain.linux.release.x86_64.so
  can_gateway/
    gateway
    config/
    dbc/
  maps/                         # 随包地图
```

目标 Linux 上解压 tar.gz 并运行 `./ExcavatorSim/ExcavatorSim.sh`，图形模式会自动
启动 Gateway；无界面的 `--headless` 模式按测试约定不自动启动。请使用上述归档脚本
保留执行权限，Windows 普通 ZIP 打包可能丢失执行位。TCP 模式不需要安装 can0 helper。

## 模拟器高程引导

Gateway 按当前机型标定计算齿尖中心高程，并提供状态查询和高度校准接口。无需开启 CAN 录制。模拟器设置开关、支持机型、零点生命周期与验证见 [高程引导](../../docs/elevation-guidance.md)。
