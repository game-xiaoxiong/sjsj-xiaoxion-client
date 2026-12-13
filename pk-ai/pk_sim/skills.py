#!/usr/bin/env python3
"""
校场 PK 技能数据加载（W6-3）：从 maiyatang-knowledge.json + 游戏配置抽 CD/范围/倍率/控制标记。
输出标准化 SkillTemplate 字典：{slot: SkillTemplate} 供 engine 直接使用。

knowledge.json 结构：
[
  {
    "kind": "soul",
    "key": "soul:10026",
    "name": "刘备",
    "text": "武魂：刘备（ID 10026）...\n[active] 致残：前刺并使敌人减速 ... 满级(10)：攻击倍率420% ...\n[active] 义剑：...",
    "learnedAt": 1796052363840,
    "vector": [...]
  },
  ...
]
"""
import json
import re
from pathlib import Path
from typing import Dict, List, Optional, Any, Tuple

from pk_sim.engine import SkillTemplate
from pk_sim.combat import HitTestMethod

CONTROL_KEYWORDS = [
    '眩晕', '晕眩', '定身', '击飞', '浮空', '冰冻', '冻结', '束缚', '禁锢',
    '沉默', '恐惧', '击倒', '倒地', '石化', '麻痹', '减速', '击退', '拉回', '吸附',
    '上勾', '升龙', '推回', '位移', '引力', '眩晕'
]

# 技能类型标记
SKILL_TYPE_ACTIVE = 'active'
SKILL_TYPE_PASSIVE = 'passive'
SKILL_TYPE_TALENT = 'talent'
SKILL_TYPE_AWAKE = 'awake'

MULTIPLIER_RE = re.compile(r'攻击倍率(\d+)%')
COOLDOWN_RE = re.compile(r'冷却时间[：:]\s*(\d+(?:\.\d+)?)')
RANGE_RE = re.compile(r'射程[：:]\s*(\d+(?:\.\d+)?)')
CD_RE = re.compile(r'\(CD(\d+)ms')
MP_RE = re.compile(r'耗蓝(\d+)')
RANGE_DETAIL_RE = re.compile(r'范围(\d+),(\d+),(\d+),(\d+)')

# 从文本行解析技能名和槽位
SKILL_LINE_RE = re.compile(r'\[(active|passive|talent|awake)\]\s*([^：:]+)[：:]')


def load_knowledge_base(kb_path: str):
    """加载 maiyatang-knowledge.json（根节点可能是数组或对象）"""
    with open(kb_path, 'r', encoding='utf-8') as f:
        data = json.load(f)
    # 兼容：根是数组或 {records: [...]}
    if isinstance(data, list):
        return data
    if isinstance(data, dict) and 'records' in data:
        return data['records']
    return []


def extract_skill_info_from_kb(kb_records) -> Dict[str, Dict]:
    """
    从知识库提取技能信息：{skill_name: {multiplier, has_control, cooldown, range, description, type}}
    解析 text 字段中的 [active] 致残：... 满级(10)：攻击倍率420% ...
    """
    cache = {}
    for record in kb_records:
        if record.get('kind') != 'soul':
            continue
        text = str(record.get('text', ''))
        lines = text.split('\n')
        soul_name = record.get('name', '')
        soul_id = None
        # 从 key 或 text 提取 soul_id
        key = record.get('key', '')
        if key.startswith('soul:'):
            try:
                soul_id = int(key.split(':')[1])
            except Exception:
                pass
        
        for line in lines:
            line = line.strip()
            if not line:
                continue
            # 匹配 [active] 致残：... 或 [talent] 普通攻击：...
            m = SKILL_LINE_RE.match(line)
            if not m:
                continue
            skill_type = m.group(1)
            skill_name = m.group(2).strip()
            if not skill_name:
                continue
            
            # 提取倍率
            mult = 100
            mm = MULTIPLIER_RE.search(line)
            if mm:
                mult = max(100, min(600, int(mm.group(1))))
            
            # 控制标记
            has_control = any(kw in line for kw in CONTROL_KEYWORDS)
            
            # 冷却时间
            cd = 0
            mm = CD_RE.search(line)
            if mm:
                cd = int(mm.group(1))
            
            # 蓝耗
            mp = 0
            mm = MP_RE.search(line)
            if mm:
                mp = int(mm.group(1))
            
            # 射程详情
            range_x = range_y = range_r = 0
            mm = RANGE_DETAIL_RE.search(line)
            if mm:
                range_x = int(mm.group(1))
                range_y = int(mm.group(2))
                range_r = int(mm.group(3))
            
            # 判定 hit_test_method：根据技能名/类型推断
            hit_test_method = 1  # 默认线性
            if skill_type == 'talent':
                hit_test_method = 1
            elif '自心' in line or '圆形' in line or '范围内' in line:
                hit_test_method = 2
            elif '扇形' in line:
                hit_test_method = 4
            
            # 槽位推断：active 1-6，talent 为普攻，passive/awake 不占槽位
            slot = 0
            if skill_type == SKILL_TYPE_ACTIVE:
                # 简单分配：按出现顺序 1-6
                pass  # 后续在 build_skill_templates 中分配
            
            cache[skill_name] = {
                'name': skill_name,
                'soul_id': soul_id,
                'soul_name': soul_name,
                'type': skill_type,
                'multiplier': mult,
                'has_control': has_control,
                'cooldown': cd,
                'mp': mp,
                'range_x': range_x,
                'range_y': range_y,
                'range_r': range_r,
                'hit_test_method': hit_test_method,
                'description': line[:300]
            }
    return cache


def parse_game_config_skills(config_path: str) -> List[Dict]:
    """
    解析游戏配置文件（XML/JSON/二进制导出），返回技能列表。
    这里假设已有导出的 JSON 格式：[{id, name, hitTestMethod, x, y, rangeX, rangeY, rangeR, hitDelay, coolTime, consumeMP, ...}]
    """
    try:
        with open(config_path, 'r', encoding='utf-8') as f:
            data = json.load(f)
        if isinstance(data, list):
            return data
        if isinstance(data, dict) and 'skills' in data:
            return data['skills']
    except Exception:
        pass
    return []


def build_skill_templates(kb_path: str, game_config_path: str = '') -> Dict[int, Dict[int, SkillTemplate]]:
    """
    构建武魂 -> 槽位 -> SkillTemplate 映射。
    优先用游戏配置的结构化字段，KB 补充倍率/控制/冷却。
    返回：{soul_id: {slot: SkillTemplate}}
    """
    kb_records = load_knowledge_base(kb_path)
    kb_cache = extract_skill_info_from_kb(kb_records)
    game_skills = parse_game_config_skills(game_config_path) if game_config_path else []

    # 建立游戏配置技能索引：name -> config
    game_by_name = {}
    for sk in game_skills:
        name = str(sk.get('name', '')).strip()
        if name:
            game_by_name[name] = sk

    # 按武魂分组 active 技能，分配槽位 1-6
    soul_skills: Dict[int, List[Dict]] = {}
    for name, info in kb_cache.items():
        if info['type'] != SKILL_TYPE_ACTIVE:
            continue
        soul_id = info.get('soul_id')
        if not soul_id:
            continue
        soul_skills.setdefault(soul_id, []).append(info)

    # 为每个武魂的 active 技能分配槽位（按冷却时间排序或出现顺序）
    result = {}
    for soul_id, skills in soul_skills.items():
        # 简单按冷却时间升序分配槽位
        skills_sorted = sorted(skills, key=lambda s: s.get('cooldown', 999999))
        slots = {}
        for idx, sk in enumerate(skills_sorted[:6], 1):
            gc = game_by_name.get(sk['name'], {})
            tmpl = SkillTemplate(
                id=gc.get('id', idx),
                name=sk['name'],
                hit_test_method=gc.get('hitTestMethod', sk.get('hit_test_method', 1)),
                x=gc.get('x', 0),
                y=gc.get('y', 0),
                range_x=gc.get('rangeX', gc.get('range_x', sk.get('range_x', 0))),
                range_y=gc.get('rangeY', gc.get('range_y', sk.get('range_y', 0))),
                range_r=gc.get('rangeR', gc.get('range_r', sk.get('range_r', 0))),
                hit_delay=gc.get('hitDelay', gc.get('hit_delay', 0)),
                cool_time=gc.get('coolTime', gc.get('cool_time', sk.get('cooldown', 0))),
                consume_mp=gc.get('consumeMP', gc.get('consume_mp', sk.get('mp', 0))),
                consume_type=gc.get('consumeType', gc.get('consume_type', 0)),
                prev_action=gc.get('prevAction', gc.get('prev_action', '')),
                next_skill=gc.get('nextSkill', gc.get('next_skill', '')),
                cast_by_key=gc.get('castByKey', gc.get('cast_by_key', False)),
                multiplier=sk.get('multiplier', 100),
                has_control=sk.get('has_control', False)
            )
            slots[idx] = tmpl
        if slots:
            result[soul_id] = slots

    return result


def get_skill_templates_for_profile(profile: Dict, templates: Dict[int, Dict[int, SkillTemplate]]) -> Dict[int, SkillTemplate]:
    """
    根据角色配置（soulId + slots）筛选技能模板。
    profile: {soulId, level, slots: [{slot, skills: [{id, name}]}]}
    """
    soul_id = profile.get('soulId', 0)
    soul_templates = templates.get(soul_id, {})
    result = {}
    for slot_info in profile.get('slots', []):
        slot = slot_info.get('slot', 0)
        if not (1 <= slot <= 6):
            continue
        for sk in slot_info.get('skills', []):
            name = str(sk.get('name', '')).strip()
            if name and slot in soul_templates:
                result[slot] = soul_templates[slot]
            break
    return result


def export_templates_json(templates: Dict[int, Dict[int, SkillTemplate]], out_path: str):
    """导出为 JSON，供 engine/env 直接加载"""
    serializable = {}
    for soul_id, slots in templates.items():
        serializable[soul_id] = {}
        for slot, tmpl in slots.items():
            serializable[soul_id][slot] = {
                'id': tmpl.id,
                'name': tmpl.name,
                'hit_test_method': tmpl.hit_test_method,
                'x': tmpl.x,
                'y': tmpl.y,
                'range_x': tmpl.range_x,
                'range_y': tmpl.range_y,
                'range_r': tmpl.range_r,
                'hit_delay': tmpl.hit_delay,
                'cool_time': tmpl.cool_time,
                'consume_mp': tmpl.consume_mp,
                'consume_type': tmpl.consume_type,
                'prev_action': tmpl.prev_action,
                'next_skill': tmpl.next_skill,
                'cast_by_key': tmpl.cast_by_key,
                'multiplier': tmpl.multiplier,
                'has_control': tmpl.has_control
            }
    # 确保目录存在
    import os
    os.makedirs(os.path.dirname(out_path) or '.', exist_ok=True)
    with open(out_path, 'w', encoding='utf-8') as f:
        json.dump(serializable, f, ensure_ascii=False, separators=(',', ':'))
    print(f"[pk_sim] 导出技能模板 {len(serializable)} 武魂 -> {out_path}")


def load_templates_json(path: str) -> Dict[int, Dict[int, SkillTemplate]]:
    """从 JSON 加载技能模板"""
    with open(path, 'r', encoding='utf-8') as f:
        data = json.load(f)
    result = {}
    for soul_id, slots in data.items():
        result[int(soul_id)] = {}
        for slot, tmpl in slots.items():
            result[int(soul_id)][int(slot)] = SkillTemplate(**tmpl)
    return result


def main():
    import argparse
    parser = argparse.ArgumentParser()
    parser.add_argument('--kb', required=True, help='maiyatang-knowledge.json 路径')
    parser.add_argument('--config', default='', help='游戏技能配置 JSON（可选）')
    parser.add_argument('--out', default='data/skill_templates.json', help='输出路径')
    args = parser.parse_args()

    templates = build_skill_templates(args.kb, args.config)
    export_templates_json(templates, args.out)

    # 统计
    total_skills = sum(len(slots) for slots in templates.values())
    print(f"[pk_sim] 共 {len(templates)} 武魂, {total_skills} 技能槽")


if __name__ == '__main__':
    main()