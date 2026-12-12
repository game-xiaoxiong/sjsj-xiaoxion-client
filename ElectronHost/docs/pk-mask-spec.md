# 校场 PK 动作掩码规范

> 代码：`ElectronHost/src/pk-mask.js`（线上）、`ElectronHost/tools/pk_mask.py`（训练镜像，随仓库；`maiyatang-ai` 可直接引用）。
> 一致性测试：`node tools/test-pk-mask.js`（含与 Python 的逐位比对）。
> 纵深防御：Hook 的 `applyPKAIDecision` 仍会再校验范围/冷却/碰撞，掩码通过不代表一定执行。

## 输入

紧凑观测 v1（见 `pk-obs-schema-v1.md`）。只使用 `me[2..3]`（位置）、`en[0..1]`（相对位置）、
`rd`（可用技能）、`g`（局部可走性）、`k`（J/KJ 距离）。

## 输出

```
{
  mv: { up, down, left, right },   // 四向移动是否可走
  j: bool,                          // J 普攻
  kj: bool,                         // K+J 远距普攻
  sk: { 1..6: bool }                // 技能槽是否可用且够得着
}
```

## 判定

| 动作 | 条件 |
|---|---|
| 移动 | 用 `x ± 24`、`y ± 18` 探测目标格（与 Hook `applyPKAIDecision` 的 24/18 一致）；目标格为 `'1'` 则禁止；越界/无网格按可走 |
| J | `|dy| ≤ 12` 且 `|dx| ≤ J距离 + 12` |
| KJ | `|dy| ≤ 12` 且 `|dx| ≤ KJ距离` |
| 技能（方式 1） | `|dx| < reach - 12` 且 `|dy| < max(12, Y容差)` |
| 技能（方式 2） | `dx² + dy² < reach² × 0.7` |
| 技能（其他） | `|dx| < 100` 且 `|dy| < 30` |

`reach` / `Y容差` 由紧凑观测的 `rd` 提供，定义见观测 schema。

## 使用点

1. **桥（`src/pk-agent-bridge.js`）**：每拍校验大脑动作；越权则降级为 `{0,0,wait,0}`，计数并限频打日志
   （`[PK掩码] 动作越权已降级`）。
2. **回放校验（`tools/pk-replay-stats.js --verify`）**：历史动作必须仍然合法；不合法说明录制/版本有问题。
3. **训练（P1）**：BC/RL 的 action mask 直接调用 Python 镜像，保证训练与上线同构。

## 版本与一致性

- 修改任一判定条件，必须同时改 JS、Python，并更新 `tools/test-pk-mask.js` 的用例。
- 测试会生成 8 组真实规则大脑场景，要求“大脑动作 100% 落在掩码内”；新增大脑动作类型时必须补场景。
