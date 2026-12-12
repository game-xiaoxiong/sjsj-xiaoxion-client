"""PPO 课程学习：按训练进度逐步提高对手强度。

弱敌阶段让策略先学会移动、普攻、技能范围；正常阶段学习攻防转换；
强敌阶段逼迫策略利用控制、躲避与资源管理。对手强度只缩放技能倍率与
移动速度，血量不变，避免早期就因数值碾压而学不到东西。
"""
from . import pk_sim

# (进度上限, 名称, 对手强度倍率)
DEFAULT_STAGES = [
    (0.30, 'easy', 0.6),
    (0.70, 'normal', 1.0),
    (1.00, 'hard', 1.4),
]


class Curriculum:
    def __init__(self, stages=None):
        self.stages = list(stages or DEFAULT_STAGES)
        if not self.stages:
            self.stages = list(DEFAULT_STAGES)
        # 保证以 1.0 收尾，精确对局分布。
        self.stages[-1] = (1.0, self.stages[-1][1], self.stages[-1][2])

    def stage(self, step, total_steps):
        """返回当前位置的阶段名与对手强度倍率。"""
        total = max(1, int(total_steps or 1))
        progress = max(0.0, min(1.0, float(step) / total))
        for limit, name, scale in self.stages:
            if progress <= limit + 1e-9:
                return name, float(scale)
        return self.stages[-1][1], float(self.stages[-1][2])

    def scale(self, step, total_steps):
        return self.stage(step, total_steps)[1]


def selftest():
    curriculum = Curriculum()
    assert curriculum.scale(0, 1000) == 0.6
    assert curriculum.scale(300, 1000) == 0.6
    assert curriculum.scale(301, 1000) == 1.0
    assert curriculum.scale(700, 1000) == 1.0
    assert curriculum.scale(701, 1000) == 1.4
    assert curriculum.scale(1000, 1000) == 1.4
    # 自定义阶段。
    custom = Curriculum([(0.5, 'weak', 0.5), (1.0, 'even', 1.0)])
    assert custom.stage(100, 400) == ('weak', 0.5)
    assert custom.stage(300, 400) == ('even', 1.0)
    # 模拟器接受对手强度且不越界。
    match = pk_sim.Match(pk_sim.KB(), seed=3, opponent_scale=1.4)
    assert match.enemy.speed_scale == 1.4
    match2 = pk_sim.Match(pk_sim.KB(), seed=3, opponent_scale=5.0)
    assert match2.opponent_scale == 2.0  # 上限裁剪
    print('[pk_curriculum] OK stages=%d' % len(curriculum.stages))


if __name__ == '__main__':
    import sys
    code = 0
    try:
        selftest()
    except AssertionError as error:
        print('[pk_curriculum] FAIL ' + str(error))
        code = 1
    sys.exit(code)
