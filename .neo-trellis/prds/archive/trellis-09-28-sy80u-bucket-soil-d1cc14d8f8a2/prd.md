# SY80U native bucket soil and cutting

User request: fix protruding contained-soil slab and cutting/collision geometry on 80U ordinary bucket.

Root causes: stale rim coordinates in legacy fill profile; cavity axes along mouth length; native cutter excludes SY80U.

Implement: measured inner-mouth + lining via shared baker (native catalog support), aligned contact regions, native cutting. Preserve original GLB, joint frames, capacities, authority ledger and unrelated gateway edits.

Agent automated: deterministic bake, mesh containment at low/full stock, cutter deep/exit/negative checks and relevant shared regressions.
Human manual: switch SY80U + ordinary bucket, dig/curl/carry/dump; verify soil remains inside shell and continuous cuts leave no thin wall. Pending.

## Status: completed (2026-10-21)

Marked completed and archived per explicit user directive on 2026-10-21
("对实施中的16个PRD直接标记为完成并归档" — batch directive covering all
in_progress PRDs). Prior checkpoints recorded implementation delivered and
agent-automated acceptance evidence; user-visible/manual review items were
superseded by this directive. Prior recorded limitations remain preserved in
this document as historical limits, not outstanding acceptance.
