# standard_rt 协议资产说明

本目录对应 `standard_rt` profile：默认树根 IMU、树根 GNSS；profile 配置默认启用回转传感器。计划适用机型为 SY135CLI4L、SY135CHI4L、155W、SY205CCM4LL、SY550C2I4KH。以下清单按本目录 `dbc/` 下的 CSV/DBC 汇总，表示协议资产可解码的报文，不代表对应传感器一定安装，也不代表 runtime parser 当前会消费每个生成 API。

## CAN1

人工维护文件：[CSV](dbc/can1.standard_rt.csv)，对应 DBC：[can1.standard_rt.dbc](dbc/can1.standard_rt.dbc)。该链路复用现有 CAN1 UDS 上送通道。

| CAN ID | 传感器 / 报文 | 信号 |
|---|---|---|
| `0x00000256` | 行走先导压力 | `Left_Pilot_Pressure`, `Right_Pilot_Pressure` |
| `0x18AA8000` | 合并压力帧 | `Pressure_Big`, `Pressure_Small` |
| `0x18FFF900` / `0x18FFF901` | 大腔 / 小腔压力 | `pressure`, `Reserved` |
| `0x18FFD001` / `0x18FFCE01` / `0x18FFCF01` | 动臂 / 斗杆 / 铲斗数字油缸 | `Position`, `Velocity`, `State`, `Error`, `Limit`, `Counter` |

## CAN3

人工维护文件：[CSV](dbc/can3.standard_rt.csv)，对应 DBC：[can3.standard_rt.dbc](dbc/can3.standard_rt.dbc)。

| CAN ID | 传感器 / 报文 | 信号 |
|---|---|---|
| `0x18F00000` | 车体 IMU 姿态 | `Pitch_Angle`, `Roll_Angle`, `Yaw_Angle`, `Reserved_1`, `Reserved_2` |
| `0x18F00004` | 车体 IMU 角速度/角加速度 | `Angular_Velocity_1`, `Angular_Acceleration_1`, `Angular_Velocity_2`, `Angular_Acceleration_2` |
| `0x18F10000` | 动臂 IMU 姿态 | `Pitch_Angle`, `Roll_Angle`, `Yaw_Angle`, `Reserved_1`, `Reserved_2` |
| `0x18F10004` | 动臂 IMU 角速度/角加速度 | `Angular_Velocity_1`, `Angular_Acceleration_1`, `Angular_Velocity_2`, `Angular_Acceleration_2` |
| `0x18F20000` | 斗杆 IMU 姿态 | `Pitch_Angle`, `Roll_Angle`, `Yaw_Angle`, `Reserved_1`, `Reserved_2` |
| `0x18F20004` | 斗杆 IMU 角速度/角加速度 | `Angular_Velocity_1`, `Angular_Acceleration_1`, `Angular_Velocity_2`, `Angular_Acceleration_2` |
| `0x18F30000` | 铲斗 IMU 姿态 | `Pitch_Angle`, `Roll_Angle`, `Yaw_Angle`, `Reserved_1`, `Reserved_2` |
| `0x18F30004` | 铲斗 IMU 角速度/角加速度 | `Angular_Velocity_1`, `Angular_Acceleration_1`, `Angular_Velocity_2`, `Angular_Acceleration_2` |
| `0x18F40000` | 双节臂第二臂 IMU 姿态 | `Roll_Angle`, `Pitch_Angle`, `Yaw_Angle`, `Reserved_1`, `Reserved_2`；映射至 `VehicleInput.bom2` |
| `0x18FFD001` | 动臂数字油缸 | `Position`, `Velocity`, `State`, `Error`, `Limit`, `Counter` |
| `0x18FFCE01` | 斗杆数字油缸 | `Position`, `Velocity`, `State`, `Error`, `Limit`, `Counter` |
| `0x18FFCF01` | 铲斗数字油缸 | `Position`, `Velocity`, `State`, `Error`, `Limit`, `Counter` |

**资产缺口：**profile 配置默认启用回转传感器，但本目录 CAN3 CSV/DBC 当前没有回转角度报文定义；该套资产目前不能据此提供回转角度 generated API。profile 还将 `swing_boom` 列为可选，但当前 CSV/DBC 也没有偏摆报文定义。第二臂 IMU 目前只加入姿态报文，角速度与角加速度字段尚未接入业务输出。

IMU 姿态角度比例为 `0.01 度`；角速度和角加速度比例均为 `0.01`，具体物理单位见 CSV/DBC。供应商尚未定义的字段保留为 `Reserved_*` 或带编号的轴信号，不应按具体轴含义解释。数字油缸位移为无符号 16 位小端、比例 `0.1 mm`；速度为有符号 16 位小端、比例 `0.1 mm/s`。

## CAN4

人工维护文件：[CSV](dbc/can4.standard_rt.csv)，对应 DBC：[can4.standard_rt.dbc](dbc/can4.standard_rt.dbc)。

| CAN ID / PGN | 传感器 / 报文 | 信号 |
|---|---|---|
| `0x09F80230` | NMEA 2000 COG/SOG rapid update | `Sequence_ID`, `COG_Reference`, `NMEA_Reserved_1`, `Course_Over_Ground`, `Speed_Over_Ground`, `NMEA_Reserved_2`, `Sol_Status`, `Pos_Type` |
| `0x09F80530`，PGN 129029 | GNSS 定位快速分组包 | `Sequence_ID`, `Position_Date`, `Position_Time`, `Latitude`, `Longitude`, `Altitude`, `Type_of_System`, `Method_GNSS`, `Integrity`, `NMEA_Reserved`, `Number_of_SVs`, `HDOP`, `PDOP`, `Geoidal_Separation`, `Number_of_Reference_Stations`, `Reference_Station_Type_1`, `Reference_Station_ID_1`, `Age_of_DGNSS_Corrections_1`, `Heading_Standard_Deviation` |
| `0x18EA30FE` | TR206 RTCM 差分数据传输 | `Diff_data` |

PGN 129029 在 DBC 中以 64 字节虚拟载荷描述，供组包后的 generated API 解码；实际链路使用 DLC=8 的经典 CAN 分片，按 8 帧组装 51 字节业务载荷，并非单条 DLC=64 的物理 CAN 帧。`0x09F80530` 是 DBC 中的代表性 CAN ID，运行时按 PGN 识别时源地址可以变化。字段比例、字节序及协议注释以 CSV/DBC 为准。
