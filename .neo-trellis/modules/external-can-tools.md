## r23 / ICT r17 PC001 有界重连（2026-11-16）

本条取代r22当前发行。诊断包launcher-20261116-110149-0f8129.zip证实demo先中继再游戏时PC001 EOF导致managed_relay退出，Launcher按失败策略清理会话。Gateway生产者注册必须退休TCP连接以清除旧帧，不应取消其隔离。修复位于ict-distribution包装层，不改ICTApp/上游can_replay/Gateway。

managed_relay对EOF/网络错误进行每60秒最多3次重连，退避0.5/1/2秒，每次握手最长5秒；短暂握手成功不清预算，断开清ready/last_frame，累计帧数保留；协议/vcan初始化错误不重试，取消时释放本次task。launcher_runtime初始就绪后不再将60秒启动期限用于运行期重连。Launcher service显示重连阶段/次数/原因，耗尽仍清理会话。

r23重建service，复用r22桌面/游戏/Gateway/Adapter/地图，内置ICT r17。真实WSL+r22游戏/Gateway隔离配置验证观察connected(0)→reconnecting(1)→connected(1)，98帧且正常stop，output/reconnect-smoke-r17.json。5项重连测试Windows及WSL通过，5项WSL契约测试通过。r23整包离线检查、151文件哈希通过；ICT归档完整性另见output/ict-r17-integrity.json。未做图形业务/实物CAN验收。用户需选择r17 JSON并安装，既有非空r16路径不自动改写；本次验证仅新增r17安装，用户原配置/旧安装保留。

## 当前发行 r22 / 自动包含最新游戏与Gateway（2026-11-16）

C:/code/launcher/dist/ExcavatorLauncher-r22，下一版r23，取代r21当前发行。Launcher的scripts/build_windows.ps1默认调用build_runtime_assets.py，从本仓库当前源码隔离导出Windows游戏、重建Gateway/Web，然后构建Launcher/service/Adapter；显式双目录参数才复用旧组件。双地图复用现成PCK，ICT显式指定r16。151文件完整性核验与整包游戏→Gateway遥测/停止检查通过。源码工作区原有修改保持，dirty来源记录在子组件manifest。详情见Launcher模块。

## 当前发行 r21 / 启动模式管理（2026-11-16）

当前完整包 C:/code/launcher/dist/ExcavatorLauncher-r21，下一版r22；取代下方当前发行信息。桌面/service重建，ICT r16及其余资产沿用r20。默认策略可选固定三模式或最近启动尝试（含失败），缺省单设备演示。纯仿真由Launcher启动Gateway和游戏，使用已有wire can启用遥测，不启动Adapter；组件显示按模式过滤且残留仍参加清理。
43项Python测试、桌面/服务构建、整包遥测/停止检查通过；原生设置与三模式组件已检查。用户叫停后未继续原生重开和独立全量哈希复核，PRD保留active，详见Launcher 2026-11-16-launcher-mode-management。

## 当前发行 r20 / ICT runtime r16（2026-11-16）

当前完整包 C:/code/launcher/dist/ExcavatorLauncher-r20，下一版 r21。本条取代下方旧版当前发行信息。内置用户指定的 ICT runtime r16 三件套；Launcher/service/Adapter/game/Gateway/双地图均与 r19 哈希一致，保留行走方向修复。

output/release-smoke-r20.json passed=true；output/release-integrity-r20.json 全149文件哈希通过，上游三件套一致，隔离配置冻结服务默认识别 r16 JSON。未修改用户配置或安装数据，未进行新版 WSL 图形或实物 CAN 验收。已有非空 ICT 路径需手动改选本包 r16 JSON 并安装。

## 当前发行 r19 / Gateway 行走方向修复（2026-11-13）

当前完整包 C:/code/launcher/dist/ExcavatorLauncher-r19，下一版 r20。本条取代下方旧版“当前发行”信息；完整中间发行历史以 Launcher 自身知识为准。

本轮仅 runtime/gateway/gateway.exe 相对 r18 改变：移除姿态独有90°旋转，统一位置/姿态/天线偏移的 ENU 基准。Launcher、service、Adapter、游戏、双地图与 ICT runtime r15 均沿用已核验 r18 资产。output/release-smoke-r19.json passed=true，output/release-integrity-r19.json 的149文件哈希全部通过，无文件缺失，Gateway 与本仓库验证候选一致。未修改用户配置或安装数据；真实 CAN/ICT 行走画面验收仍待人工验证。

## 历史发行 r7 / BUSWARNING 探测修复（2026-11-09）

当前完整包 C:/code/launcher/dist/ExcavatorLauncher-r7，下一版 r8。保留runtime两地图，不含relay。Adapter与service重建，Launcher前端/游戏/Gateway复用r6。
现场证据：r6 detect 在0x53收到CAN_Read status=0x8即退出；0x51实际有五种持续手柄核心帧，0x53仍有其他有效CAN流量。不能把BUSWARNING等同初始化失败/句柄消失。
新规则仅作用于detect采样内：孤立0x8记录计数并继续有限时长采样；有警告但没有有效帧仍不可判定；组合状态、bus-off等其他错误仍失败；双匹配仍拒绝；原多ID/次数/跨度阈值不变。成功探测stderr诊断由Launcher记录warning，stdout保持单个JSON。正常run接收与发送的错误策略未改变，硬件警告根因未宣称已修复。
验证：Adapter 64 tests +29 subtests、Launcher 27 tests通过；源码及r7打包Adapter现场探测mode2/0x51通过；整包离线smoke通过（output/release-smoke-r7.json），146文件哈希核验通过。实物诊断只收帧，未启动外部CAN发送或宣称完整硬件链路验收。
本条取代下方旧发行当前版本及遇任意读取警告立即失败的规则；旧记录为历史证据。

## 当前发行 r6（2026-11-06）

完整包：C:/code/launcher/dist/ExcavatorLauncher-r6；下一版 r7，目录命名不含日期。
重建 Tauri Launcher 与 launcher-service，已包含 null 错误告警修复、status_age_ms 和实时遥测新鲜度判断，取代下方“review修复尚未发包”的阶段状态。
复用且校验 r5 未改动的游戏/Gateway/地图及 Adapter；runtime 含 service/adapter/gateway/game，不含 relay。两地图仍为 game/maps/construction.pck、urban.pck。
output/release-smoke-r6.json passed=true：冻结服务启动游戏、相对路径/配置/诊断/停止、Gateway身份与退出通过，新增游戏组件 status_age_ms 数值且≤3000ms验证通过；146文件SHA256核验通过。未进行真实PCAN/外设接收或交互式视觉验收。
以下 r5/r4 为历史交付证据，不再是当前发行。

## 当前发行与前端复核（2026-11-06）

Launcher 当前完整发行更新为 C:/code/launcher/dist/ExcavatorLauncher-r5（取代下方 r4 当前版本描述，r4记录作为历史保留）。r5包含新前端，交付证据 output/release-smoke-r5.json passed=true；146文件哈希复核通过。
本轮前端review修正正常null错误误报与缓存遥测误判实时状态，监督服务新增status_age_ms。TypeScript/Vite与27项监督测试通过；修正尚未重建进入r5，下一版需一起重建前端与service。当前视觉截图检查不替代实物操作验收。详见launcher/.neo-trellis/modules/launcher.md。


## 当前分发：ExcavatorLauncher-r4

用户确认：本次及未来发行目录一律使用 `ExcavatorLauncher-rN`，不含日期；本次 r4，后续 r5、r6 递增。scripts/assemble_release.py 自动选择 dist 中现有最大 rN+1（历史基线 r3），目标已存在则拒绝覆盖。
当前完整包：C:/code/launcher/dist/ExcavatorLauncher-r4，入口 ExcavatorLauncher.exe；复制整个目录。
包含最新导出的 CAN 菜单游戏、统一收发 Adapter、Launcher/service 和重新构建的 Gateway；runtime 仅 service/adapter/gateway/game，无 relay。game/maps 包含 construction.pck、urban.pck，保留 Terrain3D DLL 及许可文件。
验证：output/release-smoke-r4.json passed=true；实际冻结监督服务从临时目录发现相对路径、启动 headless 游戏、保存配置、导出诊断及正常停止；实际 Gateway 身份与正常退出通过。146 个文件 SHA256 核验通过。真实 PCAN/USB 模式及外部接收验收仍待用户验证。
旧日期目录为历史包，不代表当前发行；不自动删除。构建时间仍可记录于 manifest，目录名禁止日期。旧 replay 仓库删除被执行策略拒绝，仍在磁盘但不参与 r4 构建或运行。

# 外部 CAN 工具与 Launcher（当前架构，2026-11-06）

- Launcher：C:/code/launcher，根 Git；apps/launcher 桌面界面、launcher_core 进程监督、scripts 构建分发。
- Adapter：C:/code/launcher/tools/can_adapter，独立 Git；cli.py 接收入口，output.py 负责 PC001→PCAN 输出。
- Gateway：本仓库 tools/can_gateway；负责 DBC 编码/调度和 PC001 TCP Server。
- Godot：UDP 手柄消费及动作仲裁，含面板1切换菜单、左摇杆导航、右手柄左键确认。

```text
手柄 CAN → adapter → UDP → Godot
Godot → gateway → PC001 TCP → adapter → 三路外部 CAN
Launcher 管理 game/gateway/adapter；service 为其私有监督进程
```

Adapter 收发独立线程，输出不加载 DBC；输出状态独立于手柄状态。双 USB 模式、250k/500k 接线及精确 wire 契约见 C:/code/launcher/tools/can_adapter/docs/OUTPUT.md。
模式切换仍须暂停、释放通道、重新探测。无匹配/双匹配/候选不可访问不猜测。
会话身份、正常退出、禁止接管外部进程、控制 UDP 与监控分离等契约继续有效。

runtime 只包含 service/adapter/gateway/game；game/maps 必须含 construction.pck 和 urban.pck。
旧 replay 生命周期、路径配置、包装层和 runtime/relay 已移除，旧配置保存时迁移。
用户授权删除旧仓库，但执行策略拒绝，目录仍存在且不参与构建/运行；32 CSV 已另存 launcher/output/legacy-can-captures 并验证 SHA256。

## 历史记录：以下 2026-11-05 replay 架构已 superseded

> Cleanup status: repository deletion was rejected by execution policy (blocked by policy). C:/code/launcher/tools/can_replay still exists but has no active runtime/build dependency. 32 legacy CSV captures copied and SHA256-verified in output/legacy-can-captures; source repository is NOT claimed deleted.

> 2026-11-06 architecture update (supersedes replay sections below): can_replay repository retired by explicit user authorization. adapter now receives handheld CAN AND forwards Gateway PC001 TCP to three PCAN output channels; no DBC dependency. Launcher owns only game/gateway/adapter, runtime/relay removed. Old paths/wrapper/replay rules below are historical evidence. Current implementation and wire contract: C:/code/launcher/tools/can_adapter/docs/OUTPUT.md.

# 外部 CAN 工具与 Launcher

核实日期：2026-11-05。此页是跨仓库导航和接入边界；外部工具的实现以各自代码和文档为准。

## 仓库与责任

| 组件 | 当前开发位置 | 责任与入口 |
|---|---|---|
| Launcher | `C:/code/launcher`，独立 Git | `apps/launcher/` Tauri 2 + React；`launcher_core/` Python 监督进程；`scripts/` 包装与分发 |
| CAN Adapter | `C:/code/launcher/tools/can_adapter`，独立 Git | `can_adapter/cli.py`、`detection.py`、`handheld.py`、`supervision.py`；PCAN 手柄接收/解码 |
| CAN Replay | `C:/code/launcher/tools/can_replay`，独立 Git | `pcan_relay.py`、`socket_bridge.py`、`pcan_client.py`；PC001 TCP 原始帧转外部 CAN |
| CAN Gateway | 本仓库 `tools/can_gateway/` | 仿真遥测→机型 CAN 编码，PC001 TCP 服务端；见 [Gateway](can-gateway.md) |

确认规则：Launcher 根 Git 不包含 adapter/replay 的源码或历史。Launcher 下的
`ExcavatorSim`、`GuideSystem` 是本地 junction，不是复制件，不应递归删除或加入根 Git。
这些绝对路径是当前机器位置，不是分发运行契约。工具路径在 Launcher 中可配置。
本仓库 routes 只映射本地文件，不将外部绝对路径伪装成本仓库代码范围。

先读 Launcher 的 `C:/code/launcher/.neo-trellis/map.md`，再读对应模块。
Adapter 的 `README.md`、`docs/IPC.md`、`docs/PROTOCOL.md`、`docs/SUPERVISION.md`
分别解释入口、控制 IPC、物理信号、监督接口；Replay 的 `docs/PCAN_WORKSPACE.md`
和 `pcan_relay.py` 解释接线与混合波特率。

## 已确认的接入边界

```text
手柄 CAN → adapter → UDP 控制快照 → Godot CanInputRouter → 输入仲裁 → 仿真
仿真 → gateway → PC001 TCP → replay → 外部 CAN
Launcher → 进程生命周期/独立监控；不转发实时手柄输入
```

- `EXCAVATOR_LAUNCHER_SESSION` 启用外部管理。游戏不得再启动、接管、杀死或重启 Gateway；重启请求交给 Launcher。直接启动游戏时，遥测桥保持离线，也不占用 Gateway 端口。
- PC001 是 relay 的 TCP 握手身份，不是必须另启的第五个程序。
- 游戏拥有动作绑定和来源仲裁；adapter 发布物理轴，不决定挖机动作。CAN 回中不得释放其他来源的全局 Input 动作。
- adapter 控制 UDP 与 stdout JSONL 监控独立；Launcher 不与 Godot 争用控制端口。Windows 解释器转发/单文件引导器可能导致启动 PID 与 worker PID 不同，必须结合会话与受管通道判断身份。
- Gateway 正常退出使用接收端校验会话的 HTTP 接口，不凭旧状态对未知端口所有者发送无身份 shutdown。详细环境、命令及状态见 [Launcher 接入协议](../../docs/launcher-integration.md)。

## USB 与健康判定

固定接线下：mode1 手柄=0x53、CAN1=0x51、CAN3=0x52、CAN4=0x54；mode2
手柄=0x51、CAN1=0x53、CAN3=0x54、CAN4=0x52。手柄/CAN1/CAN3=250k，CAN4=500k。
启动先探测后释放候选口，再运行业务。运行中重探测需要先确认游戏暂停并释放相关硬件进程。
没有特征帧、两路匹配、候选不可访问都不允许猜模式；静默不证明具体线缆/供电/波特率故障。

进程存活、PCAN 已打开、核心帧新鲜、逐信号有效、游戏已接收、发送 API 成功、外部终端收到
是不同状态。`ready`/`connected` 不能代替逐信号 stale/invalid；急停失效时 false 是占位，
不代表解除急停。当前产品急停/先导等开关仅诊断，不实现其仿真联锁。

## 分发与验证

`scripts/assemble_release.py` 负责 Launcher 整包，`runtime/{service,adapter,relay,gateway,game}`
各自保留完整运行依赖。受管 replay 实际入口是 Launcher 的 `scripts/relay_entry.py`
或打包后的 `runtime/relay/launcher-relay.exe`，不是普通 CLI；包装层复用独立 replay API。

确认分发规则：`runtime/game/maps/{construction,urban}.pck` 必须随游戏一起分发，
保持 EXE 同级 maps 查找。缺包时组装报错，manifest 包含两包哈希。详见
[可选地图](godot-client/optional-map-packs.md)。当前已验证发行包是
`C:/code/launcher/dist/ExcavatorLauncher-20261105-r3`；后续以新构建 manifest 为准。

验证入口：Launcher `tests/test_supervisor.py` / `test_relay_wrapper.py`、
`scripts/smoke_release.py`；adapter `tests/`；本仓库 `can_input_router_test.gd`、
`launcher_session_test.gd` 和 Gateway Web tests。离线/模拟进程/包加载通过不代表真实
手柄方向、全行程、两种 USB 模式和外部 CAN 接收验收完成。
需求与证据保存在 [当前 PRD](../prds/active/2026-11-05-can-controller-launcher/prd.md)，
仍为 active；阅读此页不自动授权恢复该 PRD 的待验收工作。
