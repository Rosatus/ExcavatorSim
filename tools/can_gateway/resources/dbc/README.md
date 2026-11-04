# Bundled CAN protocols

Only catalogs used by the gateway belong here. Each catalog has its own
directory; do not put DBC files at this root or mix catalogs when loading.

| Directory | Runtime use | Files |
| --- | --- | --- |
| `standard_rt/` | SY135 / 135RT / SY135 NEO (wire model `sy135`) and SY155W | CAN1, CAN3, CAN4 |
| `sy80u/` | SY80U | CAN3, CAN4 |
| `legacy/` | SY205 and the legacy fallback for other model IDs | CAN3, CAN4 |

The historical `sy135c` filenames in `legacy/` identify the source protocol;
they are not the active SY135 protocol. All seven DBC files retain their
approved contents and startup SHA-256 checks.

`dbc_engine.model_dbc_subdir` selects the same directory for simulation
encoding and the CAN console. Distribution builds preserve this layout in
the adjacent `dbc/` directory. Explicit `--dbc-dir` paths still scan their
direct `.dbc` children.

The superseded `sy155w/` generated catalog, its `sy135c_rt_reference/` inputs
and `generate_sy155w_dbc.py` were removed after standard RT replaced them.
Their history remains available in Git.
