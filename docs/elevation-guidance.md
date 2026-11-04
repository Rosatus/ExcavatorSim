# 高程引导

在模拟器的「设置」打开「高程引导」，返回驾驶界面后，右侧显示齿尖相对高程 HUD。将齿尖置于基准位置，点击「高度校准」。校准时 gateway 把最新有效齿尖高程记录为零点；此后显示 `当前高程 - 校准高程`，单位米，正数为高于基准，负数为低于基准。再次点击可重设零点。

开关保存在 `user://operator_ui.cfg`，零点只保存在 gateway 当前会话。切换机型或重启 gateway 后需重新校准。遥测超过 1 秒未更新时不显示旧高程，也不允许校准；网络异常时 HUD 显示不可用。菜单暂停导致遥测暂停，恢复驾驶后数据重新生效。无需开启 CAN 录制或连接 ICT。

## 计算与边界

计算位于 `tools/can_gateway/elevation_guidance.py`，使用当前 profile 对应标定 TOML 的 CF/FQ/QV 长度、GO/OC 偏移以及校准后的姿态。参照 GuideSystem `shared/lib_kin/src/lib_kin.cpp` 的 `Sol_BucketTip` / `Sol_BucketENU`，显示铲斗中心齿尖，不直接读取模拟器铲尖网格坐标。安装误差已由 gateway 的逆映射/校准姿态处理，不重复施加。

支持 SY135（含共用该 profile 的变体）和 SY80U。SY155W 的实测第二段长度缺失，且模拟器 boom→boom2→arm 与 GuideSystem boom→arm→arm2 的几何映射未验证，因此显示不可用；不能靠把 `pitch_boom2` 改名为 `pitch_arm2` 就推断两套几何等价。当前计算沿用固定标定铲斗长度，不随快换属具网格自动重标定。

### 与模拟器实际齿尖的差异

高程变化不保证与模拟器实际中心齿尖严格一致。角度来自模拟器遥测，但 FK 使用的是独立标定几何：SY135 标定已于 2026-11-03 按 ICT `20261103-r3-newui-fixed` 文件更新，CF/FQ/QV 分别为 4.6543/2.5294/1.1927 m，而当前 `sy135_visual_manifest.json` 对应长度为约 4.608200/2.498600/1.212636 m。高度校准只减去固定基准，不能消除随关节角度变化的几何误差；更换属具、倾转属具或改变底盘姿态还可能引入额外差异。HUD 每 0.2 秒轮询也使动态显示存在采样延迟。

以下是旧标定（CF/FQ/QV = 4.5736/2.4926/1.2291 m）的历史结果，不适用于 2026-11-03 更新后的参数。

2026-10-29 只读数值核对：按当前 `sy135_physics_rig.json` 的关节锚点和 `KinematicArticulationState._compute_frames` 计算 frame，送入实际 `QmlCanMapper` / `tooth_elevation_m`，并与 bucket frame 变换 `sy135_soil_contract.json` 切削边中心对比。水平底盘、原生斗、中性姿态为零点，单独改变一个关节得到：

| 关节变化 | 引导高度变化 | 实际模型几何高度变化 | 引导减实际 |
|---|---:|---:|---:|
| 动臂 +10° | +0.852795 m | +0.858586 m | −5.791 mm |
| 斗杆 +10° | +0.242081 m | +0.243252 m | −1.171 mm |
| 铲斗 +10° | −0.037203 m | −0.036705 m | −0.498 mm |

这是当时资源 FK 的数值对照，不是运行游戏的实时采样，也不是全部姿态的误差上界。整机纯竖直平移 +1.25 m 的测试只验证共同平移和传输链路，不能证明关节运动时两套几何等价。

## Gateway 接口

- `GET /api/v1/status`：`status.elevation_guidance` 包含 `instance_id`、`model_id`、`valid`、`calibrated`、`elevation_m`、`relative_elevation_m`、`error`。
- `POST /api/v1/elevation/calibrate`：JSON `{"instance_id":"从状态获取的值"}`。允许 Godot-managed 模式；过期实例、无有效姿态、跨站 Origin 会拒绝。成功响应包含 `result.status.elevation_guidance`。
- 无效/过期数据的高程字段为 `null`，禁止用零值代替无效值。

## 验证

自动验证包含：独立齐次矩阵对照、车身倾斜/偏摆/长度和偏移变化、零点重设与超时、真实 UDP→gateway→HTTP 的 +1.25m 位移以及 HUD 状态测试。

人工界面检查：选择 SY135，打开设置开关并返回驾驶界面，确认右侧 HUD 可读；将齿尖置于基准点点击「高度校准」，检查显示 +0.000m；抬高/降低铲斗时检查符号与变化方向；再次校准检查归零。此检查用于视觉与操作体验，自动测试不代替人工观感确认。
