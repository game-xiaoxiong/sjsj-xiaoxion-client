"""校场 1V1 源码规则模拟器（非游戏服务端复刻）。

用途：
- 在没有真实回放时给 BC 提供示范数据；
- 给 PPO 提供可并行、可复现的训练环境；
- 给策略提供离线评测（对规则/脚本对手的胜率）。

保真度取舍（与 pk-agent-optimization-plan.md 的 P1-2C 一致）：
技能范围/倍率/CD/耗蓝取自 `maiyatang-knowledge.json`；移动、硬直、施法前摇、
命中判定按客户端规则蒸馏；不模拟地形、资源类型、网络延迟与服务器校验。
"""
import argparse
import json
import math
import random
import re
from pathlib import Path

from . import pk_actions, pk_features

DT_MS = 100
MAX_MS = 60000
ARENA = (100, 1100, 220, 520)
SPEED_X = 240.0
SPEED_Y = 160.0
BASE_ATK = 1200.0
J_REACH, J_YTOL, J_MULT, J_CD, J_STUN, J_CAST = 60, 30, 1.25, 400, 180, 100
KJ_REACH, KJ_YTOL, KJ_MULT, KJ_CD, KJ_STUN, KJ_CAST = 130, 30, 1.5, 900, 200, 120
MP_REGEN = 10.0
CONTROL = re.compile('眩晕|晕眩|定身|击飞|浮空|冰冻|冻结|束缚|禁锢|沉默|恐惧|击倒|倒地|石化|麻痹|减速|击退|拉回|吸附')
MOBILITY = re.compile('冲刺|突进|位移|闪现|跃|跳|瞬移|冲锋|后撤|翻滚|遁')
MULT = re.compile(r'攻击倍率(\d+)%')

KB_PATH = Path(__file__).resolve().parent.parent / 'maiyatang-knowledge.json'


def _num(value, fallback=0.0):
    try:
        number = float(value)
    except (TypeError, ValueError):
        return fallback
    return number if math.isfinite(number) else fallback


def _pct(value, maximum):
    return max(0, min(100, int(round(_num(value) / max(1.0, _num(maximum)) * 100))))


class KB:
    def __init__(self, path=KB_PATH):
        self.souls = {}
        try:
            data = json.loads(Path(path).read_text(encoding='utf-8'))
            for record in data.get('records', []):
                if record.get('kind') == 'soul':
                    self.souls[str(record.get('soulId'))] = record
        except (OSError, ValueError):
            self.souls = {}

    def ids(self):
        return sorted(self.souls.keys(), key=lambda v: int(v) if v.isdigit() else 0)

    def profile(self, soul_id):
        soul = self.souls.get(str(soul_id))
        if not soul:
            return default_profile(str(soul_id))
        skills = []
        for item in soul.get('skills') or []:
            if item.get('role') not in ('talent', 'active', 'awake'):
                continue
            range_text = str(item.get('range') or '')
            parts = [_num(v) for v in range_text.split(',') if v.strip() != '']
            reach = abs(parts[0]) if parts else 0.0
            ytol = abs(parts[1]) / 2 + 8 if len(parts) > 1 else 26.0
            if reach <= 0:
                continue  # 自身增益技能在模拟器里跳过
            mult = 1.0
            found = MULT.findall(str(item.get('maxLevelText') or ''))
            if found:
                mult = max(float(v) for v in found) / 100.0
            desc = str(item.get('maxLevelText') or '') + ' ' + str(item.get('name') or '')
            skills.append({
                'name': str(item.get('name') or ''),
                'reach': reach,
                'ytol': max(20.0, min(80.0, ytol)),
                'mult': max(0.8, min(6.0, mult)),
                'cd': max(800, int(_num(item.get('cool'), 6000))),
                'mp': max(0, int(_num(item.get('mp'), 0))),
                'control': bool(CONTROL.search(desc)),
                'mobility': bool(MOBILITY.search(desc)),
                'cast': 180 + int(min(400, max(0.0, mult) * 60)),
            })
        slots = skills[:6]
        if not slots:
            return default_profile(str(soul_id))
        return {'soulId': str(soul_id), 'name': soul.get('name') or str(soul_id),
                'hp': 24000, 'mp': 300, 'slots': [dict(slot=index + 1, **skill) for index, skill in enumerate(slots)]}


def default_profile(soul_id='0'):
    return {'soulId': str(soul_id), 'name': 'default', 'hp': 24000, 'mp': 300, 'slots': [
        dict(slot=1, name='突进斩', reach=250, ytol=30, mult=2.2, cd=4000, mp=20, control=False, mobility=True, cast=300),
        dict(slot=2, name='控制击', reach=200, ytol=32, mult=1.6, cd=7000, mp=25, control=True, mobility=False, cast=260),
        dict(slot=3, name='重击', reach=280, ytol=30, mult=3.2, cd=6000, mp=30, control=False, mobility=False, cast=420),
        dict(slot=4, name='远程斩', reach=320, ytol=26, mult=2.4, cd=5000, mp=25, control=False, mobility=False, cast=320),
    ]}


class Fighter:
    def __init__(self, profile, x, y, facing):
        self.profile = profile
        self.speed_scale = 1.0
        self.x, self.y = float(x), float(y)
        self.max_hp = float(profile['hp'])
        self.hp = self.max_hp
        self.max_mp = float(profile['mp'])
        self.mp = self.max_mp
        self.facing = facing
        self.cd = {slot['slot']: 0 for slot in profile['slots']}
        self.j_cd = 0
        self.kj_cd = 0
        self.stun_until = 0
        self.cast = None
        self.act = 1

    def alive(self):
        return self.hp > 0

    def slot(self, index):
        for slot in self.profile['slots']:
            if slot['slot'] == index:
                return slot
        return None

    def ready(self, slot_index, now):
        slot = self.slot(slot_index)
        return bool(slot) and self.cd.get(slot_index, 0) <= now and self.mp >= slot['mp']


class Match:
    def __init__(self, kb, seed=0, souls=None, opponent='rule', opponent_scale=1.0):
        self.kb = kb
        self.rng = random.Random(seed)
        self.seed = seed
        self.souls = souls
        self.opponent = opponent
        # 课程学习：对手强度倍率（影响技能倍率与移动速度），1.0 为公平对局。
        self.opponent_scale = max(0.4, min(2.0, float(opponent_scale)))
        self.reset()

    def reset(self, souls=None):
        self.now = 0
        self.done = False
        self.winner = 0
        self.dealt = 0.0
        self.taken = 0.0
        self._pending = []
        self._combo_until = 0
        ids = self.kb.ids() or ['0']
        if souls:
            my_id, enemy_id = souls
        else:
            my_id, enemy_id = self.rng.choice(ids), self.rng.choice(ids)
        self.me = Fighter(self.kb.profile(my_id), 420 + self.rng.randint(-40, 40), 360 + self.rng.randint(-40, 40), 1)
        self.enemy = Fighter(self.kb.profile(enemy_id), 780 + self.rng.randint(-40, 40), 360 + self.rng.randint(-40, 40), -1)
        if abs(self.opponent_scale - 1.0) > 1e-6:
            # 只缩放敌人：技能倍率与移动速度，血量不变，便于课程逐步加压。
            for slot in self.enemy.profile['slots']:
                slot['mult'] = max(0.2, min(6.0, slot.get('mult', 1.0) * self.opponent_scale))
            self.enemy.speed_scale = self.opponent_scale
        else:
            self.enemy.speed_scale = 1.0
        self.match_key = 'sim-%d-%d' % (self.seed, self.rng.randint(0, 999999))
        return self

    # ---- 观测 ----
    def compact_for(self, fighter, other):
        dx = other.x - fighter.x
        dy = other.y - fighter.y
        ready = []
        for slot in fighter.profile['slots']:
            if fighter.ready(slot['slot'], self.now):
                ready.append([slot['slot'], 1, int(slot['reach']), int(slot['ytol']),
                              int(max(100, min(600, slot.get('mult', 1.0) * 100))),
                              1 if slot.get('control') else 0])
        casting = fighter.cast
        j_cooldown = max(0, fighter.j_cd - self.now)
        kj_cooldown = max(0, fighter.kj_cd - self.now)
        enemy_cast = other.cast
        enemy_mult = enemy_cast['spec'].get('mult', 1.0) if enemy_cast else 1.0
        enemy_control = 1 if (enemy_cast and enemy_cast['spec'].get('control')) else 0
        return {
            'v': 3, 'mk': self.match_key, 't': self.now, 'r': 1,
            'me': [_pct(fighter.hp, fighter.max_hp), _pct(fighter.mp, fighter.max_mp),
                   int(round(fighter.x)), int(round(fighter.y)), fighter.facing,
                   2 if casting else (3 if fighter.stun_until > self.now else 1), 0,
                   1 if fighter.stun_until > self.now else 0,
                   int(j_cooldown), int(kj_cooldown)],
            'en': [int(round(dx)), int(round(dy)), _pct(other.hp, other.max_hp), other.facing,
                   2 if other.cast else (3 if other.stun_until > self.now else 1), 0,
                   1 if other.stun_until > self.now else 0,
                   (100 + other.cast['slot']) if other.cast else 0,
                   int(other.cast['spec']['reach']) if other.cast else 0,
                   int(other.cast['spec']['ytol'] * 2) if other.cast else 0,
                   int(max(100, min(600, enemy_mult * 100))),
                   enemy_control],
            'rd': ready, 'hz': [],
            'g': {'c': [10, 16], 'r': ['00000'] * 5},
            'k': [J_REACH, KJ_REACH], 'c': 1,
            'ar': 1 if (fighter.j_cd <= self.now and fighter.kj_cd <= self.now) else 0,
        }

    def features(self):
        return pk_features.features(self.compact_for(self.me, self.enemy))

    def allowed(self):
        return pk_actions.mask_allowed(self.compact_for(self.me, self.enemy))

    # ---- 动作 ----
    def _move(self, fighter, dx, dy):
        if fighter.stun_until > self.now or fighter.cast:
            return
        scale = getattr(fighter, 'speed_scale', 1.0)
        if dx:
            fighter.facing = 1 if dx > 0 else -1
            fighter.x = max(ARENA[0], min(ARENA[1], fighter.x + dx * SPEED_X * scale * DT_MS / 1000.0))
        if dy:
            fighter.y = max(ARENA[2], min(ARENA[3], fighter.y + dy * SPEED_Y * scale * DT_MS / 1000.0))

    def _start_attack(self, fighter, other, kind):
        if fighter.stun_until > self.now or fighter.cast:
            return False
        if kind == 'j':
            if fighter.j_cd > self.now:
                return False
            fighter.j_cd = self.now + J_CD
            spec = {'name': 'J', 'reach': J_REACH, 'ytol': J_YTOL, 'mult': J_MULT,
                    'control': False, 'mobility': False}
            cast = J_CAST
        elif kind == 'kj':
            if fighter.kj_cd > self.now:
                return False
            fighter.kj_cd = self.now + KJ_CD
            spec = {'name': 'KJ', 'reach': KJ_REACH, 'ytol': KJ_YTOL, 'mult': KJ_MULT,
                    'control': False, 'mobility': False}
            cast = KJ_CAST
        else:
            return False
        fighter.facing = 1 if other.x >= fighter.x else -1
        fighter.cast = {'slot': 0, 'spec': spec, 'hit_at': self.now + cast, 'kind': kind}
        self._pending.append((fighter, other, fighter.cast))
        return True

    def _start_skill(self, fighter, other, slot_index):
        if fighter.stun_until > self.now or fighter.cast:
            return False
        if not fighter.ready(slot_index, self.now):
            return False
        slot = fighter.slot(slot_index)
        fighter.mp -= slot['mp']
        fighter.cd[slot_index] = self.now + slot['cd']
        fighter.facing = 1 if other.x >= fighter.x else -1
        if slot['mobility']:
            direction = 1 if other.x >= fighter.x else -1
            fighter.x = max(ARENA[0], min(ARENA[1], fighter.x + direction * 120))
        fighter.cast = {'slot': slot_index, 'spec': slot, 'hit_at': self.now + slot['cast'], 'kind': 'skill'}
        self._pending.append((fighter, other, fighter.cast))
        return True

    def _apply(self, fighter, other, index):
        action = pk_actions.action_tuple(index)
        if action['attack'] == 'j':
            self._start_attack(fighter, other, 'j')
        elif action['attack'] == 'kj':
            self._start_attack(fighter, other, 'kj')
        elif action['attack'] == 'skill':
            self._start_skill(fighter, other, action['skillSlot'])
        elif action['moveX'] or action['moveY']:
            self._move(fighter, action['moveX'], action['moveY'])

    def _resolve(self):
        remaining = []
        for attacker, defender, cast in self._pending:
            if cast['hit_at'] > self.now:
                remaining.append((attacker, defender, cast))
                continue
            spec = cast['spec']
            dx = defender.x - attacker.x
            dy = defender.y - attacker.y
            in_front = dx == 0 or (dx > 0) == (attacker.facing > 0)
            if defender.alive() and in_front and abs(dx) <= spec['reach'] + 10 and abs(dy) <= spec['ytol']:
                damage = BASE_ATK * spec['mult']
                defender.hp = max(0.0, defender.hp - damage)
                if spec.get('control'):
                    defender.stun_until = max(defender.stun_until, self.now + 600)
                    defender.cast = None
                    # 被打断的施法不再结算。
                    remaining = [item for item in remaining if item[0] is not defender]
                    self._pending = [item for item in self._pending if item[0] is not defender]
                if attacker is self.me:
                    self.dealt += damage
                else:
                    self.taken += damage
                self.last_hit = {'attacker': 'me' if attacker is self.me else 'enemy',
                                 'slot': cast['slot'], 'damage': damage,
                                 'control': bool(spec.get('control'))}
            else:
                self.last_hit = {'attacker': 'me' if attacker is self.me else 'enemy',
                                 'slot': cast['slot'], 'damage': 0, 'whiff': True}
            attacker.cast = None
        self._pending = remaining

    def _terminal(self):
        if not self.me.alive() or not self.enemy.alive():
            self.done = True
            self.winner = 2 if self.enemy.alive() else (1 if self.me.alive() else 0)
            return True
        if self.now >= MAX_MS:
            self.done = True
            self.winner = 1 if self.me.hp > self.enemy.hp else (2 if self.enemy.hp > self.me.hp else 0)
            return True
        return False

    def step(self, action_index, opponent_action=None):
        if self.done:
            return self.features(), 0.0, True, {'mask': self.allowed(), 'winner': self.winner,
                                                'matchKey': self.match_key, 'souls': self.souls}
        before_dealt, before_taken = self.dealt, self.taken
        self.now += DT_MS
        for fighter in (self.me, self.enemy):
            fighter.mp = min(fighter.max_mp, fighter.mp + MP_REGEN * DT_MS / 1000.0)
            if fighter.stun_until and fighter.stun_until <= self.now:
                fighter.stun_until = 0
        self._apply(self.me, self.enemy, action_index)
        opponent = 'scripted' if self.opponent == 'scripted' else 'rule'
        if opponent_action is None:
            opponent_action = (ScriptedPolicy() if opponent == 'scripted' else RulePolicy())                 .choose(self, self.enemy, self.me)
        self._apply(self.enemy, self.me, opponent_action)
        self._resolve()
        dealt = self.dealt - before_dealt
        taken = self.taken - before_taken
        reward = dealt / max(1.0, self.enemy.max_hp) * 2.0 - taken / max(1.0, self.me.max_hp) * 1.5
        # 血量优势（场面压制）：持续的正向信号，鼓励保命与消耗。
        hp_adv = (self.me.hp / max(1.0, self.me.max_hp)) - (self.enemy.hp / max(1.0, self.enemy.max_hp))
        reward += hp_adv * 0.02
        hit = getattr(self, 'last_hit', None)
        if hit and hit.get('attacker') == 'me':
            if hit.get('control'):
                # 控制命中：为后续连招创造窗口。
                reward += 0.12
                self._combo_until = self.now + 800
            elif hit.get('whiff') and hit.get('slot'):
                reward -= 0.03
            elif self._combo_until >= self.now and hit.get('damage', 0) > 0:
                # 控制后接伤害：连招奖励。
                reward += 0.08
                self._combo_until = 0
        self.last_hit = None
        terminal = self._terminal()
        if terminal:
            reward += 1.0 if self.winner == 1 else (-1.0 if self.winner == 2 else 0.0)
        return self.features(), reward, self.done, {'mask': self.allowed(), 'winner': self.winner,
                                                    'matchKey': self.match_key, 'souls': self.souls}


class RulePolicy:
    """规则对手：完全按掩码可用的动作决策（接近、技能、普攻、躲控制）。"""

    def choose(self, match, fighter, other):
        compact = match.compact_for(fighter, other)
        allowed = pk_actions.mask_allowed(compact)
        if fighter.stun_until > match.now or fighter.cast:
            return 0
        ax, ay = abs(other.x - fighter.x), abs(other.y - fighter.y)
        if other.cast and other.cast['spec'].get('control') and ax <= other.cast['spec']['reach'] + 40:
            for index in (1, 2, 3, 4):
                if allowed[index]:
                    return index
        ready = [slot for slot in fighter.profile['slots']
                 if allowed[6 + slot['slot']] and fighter.ready(slot['slot'], match.now)]
        if ready:
            best = max(ready, key=lambda slot: slot['mult'])
            return 6 + best['slot']
        if allowed[5] and fighter.j_cd <= match.now:
            return 5
        if allowed[6] and fighter.kj_cd <= match.now:
            return 6
        if ay > 12:
            want = 2 if other.y > fighter.y else 1
            if allowed[want]:
                return want
        if ax > J_REACH:
            want = 4 if other.x > fighter.x else 3
            if allowed[want]:
                return want
        return 0
class ScriptedPolicy:
    def choose(self, match, fighter, other):
        compact = match.compact_for(fighter, other)
        allowed = pk_actions.mask_allowed(compact)
        ax, ay = abs(other.x - fighter.x), abs(other.y - fighter.y)
        if ay > 26:
            return 2 if other.y > fighter.y else 1
        if ax > J_REACH and allowed[4] and other.x > fighter.x:
            return 4
        if ax > J_REACH and allowed[3] and other.x < fighter.x:
            return 3
        return 5 if allowed[5] else 0


class NeuralPolicy:
    def __init__(self, payload):
        self.payload = payload
        self.layers = payload.get('layers') or []
        self.threshold = _num(payload.get('threshold'), 0.0)

    def logits(self, compact):
        values = pk_features.features(compact)
        for layer in self.layers:
            w, b = layer.get('w') or [], layer.get('b') or []
            out = []
            for row, bias in zip(w, b):
                out.append(math.tanh(sum(float(x) * float(weight) for x, weight in zip(values, row)) + float(bias)))
            values = out
        return values

    def choose(self, match, fighter, other):
        compact = match.compact_for(fighter, other)
        allowed = pk_actions.mask_allowed(compact)
        logits = self.logits(compact)
        return pk_actions.mask_argmax(logits, allowed)


def run_match(kb, policy, opponent='rule', seed=0, souls=None):
    match = Match(kb, seed=seed, souls=souls, opponent=opponent)
    steps = 0
    while not match.done and steps < MAX_MS // DT_MS + 10:
        action = policy.choose(match, match.me, match.enemy)
        if not pk_actions.mask_allowed(match.compact_for(match.me, match.enemy))[action]:
            action = 0
        _, _, done, info = match.step(action)
        steps += 1
        if done:
            return {'winner': info['winner'], 'steps': steps, 'meHp': round(match.me.hp),
                    'enemyHp': round(match.enemy.hp), 'dealt': round(match.dealt), 'taken': round(match.taken),
                    'souls': souls}
    return {'winner': match.winner, 'steps': steps, 'meHp': round(match.me.hp),
            'enemyHp': round(match.enemy.hp), 'dealt': round(match.dealt), 'taken': round(match.taken),
            'souls': souls}


def evaluate(kb, policy, matches=20, seed=1, opponent='rule'):
    wins = losses = draws = 0
    for index in range(matches):
        result = run_match(kb, policy, opponent=opponent, seed=seed + index)
        if result['winner'] == 1:
            wins += 1
        elif result['winner'] == 2:
            losses += 1
        else:
            draws += 1
    return {'matches': matches, 'wins': wins, 'losses': losses, 'draws': draws,
            'winRate': round(wins / matches * 100, 1) if matches else 0.0}


def generate(matches, output, seed=1, opponent='rule'):
    kb = KB()
    out = Path(output)
    out.parent.mkdir(parents=True, exist_ok=True)
    rows = 0
    rule = RulePolicy()
    with out.open('w', encoding='utf-8') as handle:
        for index in range(matches):
            match = Match(kb, seed=seed + index, opponent=opponent)
            steps = 0
            while not match.done and steps < MAX_MS // DT_MS + 10:
                my_compact = match.compact_for(match.me, match.enemy)
                enemy_compact = match.compact_for(match.enemy, match.me)
                my_action = rule.choose(match, match.me, match.enemy)
                enemy_action = rule.choose(match, match.enemy, match.me)
                if not pk_actions.mask_allowed(my_compact)[my_action]:
                    my_action = 0
                if not pk_actions.mask_allowed(enemy_compact)[enemy_action]:
                    enemy_action = 0
                my_features = pk_features.features(my_compact)
                enemy_features = pk_features.features(enemy_compact)
                # 只录“真正可决策”的时刻：施法/硬直中的等待不是策略选择。
                my_turn = not match.me.cast and match.me.stun_until <= match.now
                enemy_turn = not match.enemy.cast and match.enemy.stun_until <= match.now
                _, reward, done, info = match.step(my_action, enemy_action)
                if my_turn:
                    handle.write(json.dumps({'mk': info['matchKey'] + '-a', 't': match.now, 'x': my_features,
                                             'a': my_action, 'r': round(reward, 5), 'd': 1 if done else 0,
                                             's': 'rule'}, ensure_ascii=False) + '\n')
                    rows += 1
                if enemy_turn:
                    handle.write(json.dumps({'mk': info['matchKey'] + '-b', 't': match.now, 'x': enemy_features,
                                             'a': enemy_action, 'r': round(-reward, 5), 'd': 1 if done else 0,
                                             's': 'rule'}, ensure_ascii=False) + '\n')
                    rows += 1
                steps += 1
                if done:
                    break
    return {'rows': rows, 'matches': matches, 'file': str(out)}


def selftest():
    kb = KB()
    assert kb.souls, 'knowledge base not loaded'
    rule = RulePolicy()
    result = run_match(kb, rule, seed=7)
    assert result['steps'] > 10 and result['winner'] in (1, 2), result
    assert result['dealt'] > 0, 'no damage dealt'
    scripted = ScriptedPolicy()
    result2 = run_match(kb, rule, seed=8, opponent='scripted')
    assert result2['winner'] in (1, 2), result2
    # 每一步动作都必须在掩码内。
    match = Match(kb, seed=9)
    for _ in range(50):
        allowed = match.allowed()
        action = RulePolicy().choose(match, match.me, match.enemy)
        assert allowed[action], ('rule action masked', action, allowed)
        _, _, done, _ = match.step(action)
        if done:
            break
    # 生成/训练接口的样本行结构。
    import tempfile
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / 'sim.jsonl'
        report = generate(2, path, seed=3)
        assert report['rows'] > 10
        first = json.loads(path.read_text(encoding='utf-8').splitlines()[0])
        assert len(first['x']) == pk_features.V3_FEATURE_SIZE and 0 <= first['a'] < len(pk_actions.ACTIONS)
    print('[pk_sim] OK souls=%d rows=%d' % (len(kb.souls), report['rows']))


def main(argv=None):
    parser = argparse.ArgumentParser(description='校场 PK 源码规则模拟器')
    parser.add_argument('--selftest', action='store_true')
    parser.add_argument('--generate', type=int, metavar='MATCHES')
    parser.add_argument('--out')
    parser.add_argument('--eval')
    parser.add_argument('--baseline', action='store_true', help='评测规则大脑基线')
    parser.add_argument('--matches', type=int, default=20)
    parser.add_argument('--seed', type=int, default=1)
    parser.add_argument('--opponent', default='rule', choices=['rule', 'scripted'])
    args = parser.parse_args(argv)
    if args.selftest:
        selftest()
        return 0
    if args.generate:
        if not args.out:
            parser.error('--generate 需要 --out')
        print(json.dumps(generate(args.generate, args.out, seed=args.seed, opponent=args.opponent), ensure_ascii=False))
        return 0
    if args.baseline:
        print(json.dumps(evaluate(KB(), RulePolicy(), matches=args.matches, seed=args.seed,
                                  opponent=args.opponent), ensure_ascii=False))
        return 0
    if args.eval:
        payload = json.loads(Path(args.eval).read_text(encoding='utf-8'))
        policy = NeuralPolicy(payload) if payload.get('layers') else RulePolicy()
        print(json.dumps(evaluate(KB(), policy, matches=args.matches, seed=args.seed,
                                  opponent=args.opponent), ensure_ascii=False))
        return 0
    parser.print_help()
    return 2


if __name__ == '__main__':
    import sys
    sys.exit(main())
