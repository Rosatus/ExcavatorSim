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

- `EXCAVATOR_LAUNCHER_SESSION` 启用外部管理。游戏不得再启动、接管、杀死或重启 Gateway；重启请求交给 Launcher。直接启动游戏保留原管理方式。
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
