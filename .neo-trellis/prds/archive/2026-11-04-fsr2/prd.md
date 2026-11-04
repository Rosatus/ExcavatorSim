# FSR 2 超分与时序抗锯齿接入

- ID: 2026-11-04-fsr2
- Status: completed
- Completion date: 2026-11-04
- Revision: v1
- Confirmation: 2026-11-04，完整 v1 PRD 展示后用户回复“进行开发”，确认并授权实施。

## 问题、用户与目标

当前低于 100% 的 3D 渲染比例使用 FSR 1。为模拟器用户增加 Godot 内置
FSR 2 时序重建，支持降分辨率超分以及 100% 时序抗锯齿。交付目标为功能
完整、设置可保存、兼容回退明确，不承诺画质改善幅度或性能收益。

## 范围

包含内置 FSR 2、保留 FSR 1、三种 UI 主题的算法选择和键鼠/手柄导航、
配置迁移/保存、预设/测试模式联动、质量快照/性能记录及 SY135 代表功能验证。
不包含 FSR 3/4、帧生成、动态分辨率、独立抗锯齿面板、引擎源码升级或
目标机器画质/性能对比。

## 必需行为与边界

| 画面重建 | 低于 100% | 100% |
|---|---|---|
| 自动（默认） | FSR 2 | 原生，不启用 FSR |
| FSR 1 | FSR 1 | 原生，不启用 FSR |
| FSR 2 | FSR 2 | FSR 2 时序重建 |

- 保留 100/85/75/67/50% 比例。说明 FSR 2 + 100% 不承诺提速。
- 选择/重选高性能预设重置比例为 75%，其他普通预设为 100%；保留算法偏好。
- 不额外启用独立 TAA；HUD/菜单保持原生分辨率。
- 算法与比例独立保存，重启、地图重载及 UI 主题重建恢复。旧配置缺失或非法
  算法值使用自动，旧有 100% 保持原生，低比例默认升级 FSR 2。保存失败可见。
- 支持的正常 Forward+ 会话使用 FSR 2；已知不支持环境在低比例优先回退
  可用 FSR 1，否则双线性；100% 回退原生。Headless 不声称运行 FSR。
- 保留请求值，界面说明回退，记录实际算法和原因；不承诺诊断所有驱动故障。
- 测试模式禁用算法/比例选择，退出恢复普通设置；选择普通预设退出测试时
  恢复算法偏好并应用预设默认比例。
- 质量快照及性能记录包含请求模式、实际算法、比例、回退原因。

## 验收标准

- AC-1：三主题显示算法选择，键鼠/手柄可操作且运行时生效。
- AC-2：支持的 Forward+ 中自动低比例使用 FSR 2，自动 100% 原生。
- AC-3：显式 FSR 2 五档均正确应用，包括 100%；FSR 1 符合表格。
- AC-4：预设按既有规则重置比例，保留算法；HUD/菜单不随 3D 比例降低。
- AC-5：重启/地图重载/主题切换恢复，旧/非法配置正确处理，保存失败可见。
- AC-6：不支持环境正确回退且保留请求，状态/记录准确，Headless 不冒充 GPU 验证。
- AC-7：测试模式禁用、恢复和普通预设退出符合规则。
- AC-8：性能记录包含相关字段；完成针对性自动检查及可用开发环境中正常
  Forward+ 功能冒烟，确认 FSR 2 路径可运行。不能以 Headless 替代正常渲染验证。

## 决策与延期

用户明确决定低比例默认 FSR 2、允许 FSR 2 + 100%、本次仅验收功能接入。
完整 v1 确认包括自动/FSR1/FSR2 选项及预设保留算法。
目标机器画质、拖影、闪烁、性能评估延期，不阻塞功能交付。

## 交付证据

Agent automated (2026-11-04):

| 标准 | 结果与证据 |
|---|---|
| AC-1 | PASS：video_settings_test 三主题控件、焦点遍历、手柄切页和选择信号即时应用。 |
| AC-2 | PASS：实际 Vulkan Forward+ 会话逐一验证 auto 五档 Viewport 模式。 |
| AC-3 | PASS：实际 Vulkan 会话覆盖全部三算法×五比例，逐组等待三帧并检查 Viewport 模式与比例，包括 FSR 2 + 100%。 |
| AC-4 | PASS：video_settings_test 预设重选/算法保留；performance_quality_test 验证窗口/Canvas 几何和物理频率不变。 |
| AC-5 | PASS：隔离配置落盘读取/场景重建、三主题、缺失/非法字段迁移和失败重试；验证真实用户配置字节不变。启动恢复通过同一加载流程覆盖，未另做进程重启测试。 |
| AC-6 | PASS：performance_quality_test 覆盖 Forward+/Mobile/Compatibility/headless 策略；headless video 测试验证回退提示和请求保留。Mobile/Compatibility 未额外启动 GPU 会话。 |
| AC-7 | PASS：video_settings_test 测试模式锁定、重载、退出恢复、选择普通预设退出。 |
| AC-8 | PASS：performance_quality_test 验证录制初始元数据和周期上下文；正常 Vulkan Forward+ 的 SY135-NEO 产品场景通过 video_settings_test。 |

使用锁定引擎 `4.7.2.stable.custom_build.ed1daf0bf`，编辑器 SHA256 与
`tools/godot_voxel_toolchain.json` 一致。本机实际渲染：Vulkan 1.4.359 /
Forward+ / AMD Radeon RX 9070 XT。三次检查均退出 0：

- `--headless --script res://tests/performance_quality_test.gd`：[日志](evidence/quality-headless.log)
- `--headless --script res://tests/video_settings_test.gd`：[日志](evidence/video-headless.log)
- `--rendering-method forward_plus --rendering-driver vulkan --script res://tests/video_settings_test.gd`：[日志](evidence/video-vulkan.log)

video 测试日志包含现有 Terrain3D `instance_reset_physics_interpolation()` 弃用警告，
没有脚本或渲染错误。`git diff --check` 通过。独立只读审查未发现阻塞缺陷。
实现位于 visual_quality_controller.gd、operator_ui.gd、game_menu_layout.gd；
长期契约更新至 `.neo-trellis/modules/godot-client/game-menu-hud.md`，
性能字段说明更新至 `docs/performance-capture.md`。

Human manual: 目标机器画质、操作观感与性能对比明确延期，不是本次验收条件。
