# 执行等待与空闲上限

更新日期：2026-11-06。本文记录 Runner 对 XCTest 空闲等待的上限，供主机侧契约测试核对。

普通步骤默认等待空闲 **2.0** 秒，可用环境变量 `PEREGRINE_IDLE_WAIT_SECONDS` 调整。保护步骤（弹窗、付费墙、外跳拉回等）默认同样是 2.0 秒，对应 `PEREGRINE_PROTECTED_IDLE_WAIT_SECONDS`。

合法范围是 0.1 到 5.0 秒。写成 `PEREGRINE_IDLE_WAIT_SECONDS=0`（以及 `off` / `false` / `none`）时，这一侧不再额外收紧 XCTest 自己的空闲等待。无法解析、或不在 0.1–5.0 内的值按 0 处理，保持 XCTest 原行为。

scheme `PeregrineRunner` 已把这两个变量映射为 `${PEREGRINE_*}`，因此启动 `xcodebuild` 时的同名环境变量会传入测试进程。启动页和 `cli.py` 还会同时写入 `TEST_RUNNER_PEREGRINE_IDLE_WAIT_SECONDS` 与 `TEST_RUNNER_PEREGRINE_PROTECTED_IDLE_WAIT_SECONDS`。
