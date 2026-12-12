# 校场 PK 指标口径

| 指标 | 定义 | 来源 |
|---|---|---|
| 胜率 | 胜 / 有明确胜负的场次 | 服务器结算（`CompeteViewControl.winerId`）写入回放元数据 |
| 场均输出 / 承伤 | 每局血量差累计（我方造成 / 承受） | 战术大脑 `summary()` |
| 存活时长 | 本局从进战到结算的毫秒 | 回放元数据 `durationMs` |
| 技能空放率 | 释放后未造成伤害的技能次数 / 技能释放次数 | 回放逐行动作 + 血量差（P1 精确到技能） |
| 闪避成功率 | 意图为 dodge 且未掉血的比例 | 回放 + 事件（P1） |
| 指令及时率 | 回包时仍在 TTL 内的次数 / 指挥发送次数 | 桥 `command.applied / sent` |
| 指令过期率 | 因过期或换场被丢弃 / 发送次数 | 桥 `command.stale / sent` |
| 指挥延迟 | 模型调用耗时（成功应用的平均值） | `elapsedMs` |
| 每局调用/token | 发送次数与 usage 汇总 | 回放元数据 `stats.commands` |
| 动作越权 | 掩码拒绝并降级的次数 | 桥 `replay.violations`、回放 `--verify` |
| 观测体积 | 紧凑观测 JSON 字节数 | `tools/pk-eval.js policy` |
| 本地决策耗时 | `mytPKBrainTick` 单次耗时 | `tools/test-pk-brain-flash.js` |
| 策略命中率 | 策略模式（bc）下实际使用策略动作 / 决策次数 | 回放行 `s=policy`、桥 `stats.policy` |
| 策略置信度 | 策略动作在掩码内 softmax 概率的平均值 | 桥 `stats.policy.avgConfidence` |
| 策略回退率 | hybrid 模式置信度不足回退规则的比例 | 桥 `stats.policy.fallbacks` |
| 模拟器胜率 | 策略在源码规则模拟器里对规则/脚本对手的胜率 | `python -m pk_ai.pk_sim --eval <policy>` |
