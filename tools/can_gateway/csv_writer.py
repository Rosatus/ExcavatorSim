"""CANape-style CSV writer matching docs/can_spin_test_fixed.csv dialect.

Columns: 序号,系统时间,时间标识,CAN通道,传输方向,ID号,帧类型,帧格式,长度,数据
Encoding: UTF-8 with BOM (utf-8-sig), consumed by dev_arch2.0
tools/can_replay/csv_parser.read_can_csv().
"""

from __future__ import annotations

import time
from pathlib import Path

from can_channel import CanChannel


class CanapeCsvWriter:
    def __init__(self, path: Path) -> None:
        requested = Path(path)
        self._path = requested
        self._row_count = 0
        self._sequence = 0
        suffix = 0
        while True:
            try:
                # Exclusive creation also protects against concurrent writers
                # and names left by an earlier process or clock rollback.
                self._fp = self._path.open("x", encoding="utf-8-sig", newline="", buffering=1)
                break
            except FileExistsError:
                suffix += 1
                self._path = requested.with_name(f"{requested.stem}_{suffix}{requested.suffix}")
        header = ",".join(
            [
                "序号",
                "系统时间",
                "时间标识",
                "CAN通道",
                "传输方向",
                "ID号",
                "帧类型",
                "帧格式",
                "长度",
                "数据",
            ]
        )
        self._fp.write(header + "\r\n")

    @property
    def path(self) -> Path:
        return self._path

    @property
    def row_count(self) -> int:
        return self._row_count

    def append(self, can_id: int, payload: bytes, channel: CanChannel = "ch0") -> None:
        if len(payload) > 8:
            raise ValueError(f"CAN payload must be at most 8 bytes, got {len(payload)}")
        extended = can_id > 0x7FF
        now = time.localtime()
        milliseconds = int(time.time() * 1000) % 1000
        system_time = (
            f'="{now.tm_hour:02d}:{now.tm_min:02d}:{now.tm_sec:02d}.{milliseconds:03d}"'
        )
        row = ",".join(
            [
                f"{self._sequence:05d}",
                system_time,
                hex(self._sequence),
                channel,
                "接收",
                f"0x{can_id:08X}" if extended else f"0x{can_id:03X}",
                "数据帧",
                "扩展帧" if extended else "标准帧",
                f"0x{len(payload):02X}",
                "x| " + payload.hex(" ").upper(),
            ]
        )
        self._fp.write(row + "\r\n")
        self._sequence += 1
        self._row_count += 1

    def close(self) -> None:
        self._fp.flush()
        self._fp.close()
