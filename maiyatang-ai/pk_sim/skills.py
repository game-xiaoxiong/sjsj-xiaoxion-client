#!/usr/bin/env python3
"""
校场 PK 技能数据加载（W6-3）：从 maiyatang-knowledge.json + 游戏配置抽 CD/范围/倍率/控制标记。
输出标准化 SkillTemplate 字典：{slot: SkillTemplate} 供 engine 直接使用。
"""
import json
import re
from pathlib import Path
from typing import Dict, List, Optional, Any, Tuple
from .engine import SkillTemplate, HitTestMethod

CONTROL_KEYWORDS = [
    '眩晕', '晕眩', '定身', '击飞', '浮空', '冰冻', '冻结', '束缚', '禁锢',
    '沉默', '恐惧', '击倒', '倒地', '石化', '麻痹', '减速', '击退', '拉回', '吸附',
    '上勾', '升龙', '推回', '位移', '引力', '眩晕'
]

MULTIPLIER_RE = re.compile(r'攻击倍率(\d+)%')
COOLDOWN_RE = re.compile(r'冷却时间[：:]\s*(\d+(?:\.\d+)?)')
RANGE_RE = re.compile(r'射程[：:]\s*(\d+(?:\.\d+)?)')


def load_knowledge_base(kb_path: str) -> Dict[str, Any]:
    """加载 maiyatang-knowledge.json"""
    with open(kb_path, 'r', encoding='utf-8') as f:
        return json.load(f)


def extract_skill_info_from_kb(kb: Dict) -> Dict[str, Dict]:
    """
    从知识库提取技能信息：{skill_name: {multiplier, has_control, description}}
    """
    cache = {}
    for record in kb.get('records', []):
        if record.get('kind') != 'soul':
            continue
        text = str(record.get('text', ''))
        lines = text.split('\n')
        skills = record.get('skills', [])
        for skill in skills:
            name = str(skill.get('name', '')).strip()
            if not name:
                continue
            # 合并技能文本
            skill_text = str(skill.get('maxLevelText', ''))
            # 找描述行
            for line in lines:
                if f'] {name}' in line:
                    skill_text += ' ' + line
                    break
            # 提取倍率
            mult = 100
            m = MULTIPLIER_RE.search(skill_text)
            if m:
                mult = max(100, min(600, int(m.group(1))))
            # 控制标记
            has_control = any(kw in skill_text for kw in CONTROL_KEYWORDS)
            # 冷却时间（如果有）
            cd = 0
            m = COOLDOWN_RE.search(skill_text)
            if m:
                cd = int(float(m.group(1)) * 1000)
            # 射程
            rng = 0
            m = RANGE_RE.search(skill_text)
            if m:
                rng = int(float(m.group(1)))
            cache[name] = {
                'multiplier': mult,
                'has_control': has_control,
                'cooldown': cd,
                'range': rng,
                'description': skill_text[:200]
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
    kb_cache = extract_skill_info_from_kb(load_knowledge_base(kb_path))
    game_skills = parse_game_config_skills(game_config_path) if game_config_path else []

    # 建立游戏配置技能索引：name -> config
    game_by_name = {}
    for sk in game_skills:
        name = str(sk.get('name', '')).strip()
        if name:
            game_by_name[name] = sk

    # 从 KB 记录中重构武魂技能表
    kb = load_knowledge_base(kb_path)
    result = {}

    for record in kb.get('records', []):
        if record.get('kind') != 'soul':
            continue
        soul_id = record.get('id', 0)
        if not soul_id:
            continue
        slots = {}
        for skill in record.get('skills', []):
            slot = skill.get('slot', 0)
            if not (1 <= slot <= 6):
                continue
            name = str(skill.get('name', '')).strip()
            if not name:
                continue
            # 合并配置
            gc = game_by_name.get(name, {})
            info = kb_cache.get(name, {})
            tmpl = SkillTemplate(
                id=skill.get('id', gc.get('id', 0)),
                name=name,
                hit_test_method=gc.get('hitTestMethod', skill.get('hitTestMethod', 0)),
                x=gc.get('x', skill.get('x', 0)),
                y=gc.get('y', skill.get('y', 0)),
                range_x=gc.get('rangeX', gc.get('range_x', skill.get('rangeX', info.get('range', 0)))),
                range_y=gc.get('rangeY', gc.get('range_y', 0)),
                range_r=gc.get('rangeR', gc.get('range_r', 0)),
                hit_delay=gc.get('hitDelay', gc.get('hit_delay', 0)),
                cool_time=gc.get('coolTime', gc.get('cool_time', info.get('cooldown', 0))),
                consume_mp=gc.get('consumeMP', gc.get('consume_mp', 0)),
                consume_type=gc.get('consumeType', gc.get('consume_type', 0)),
                prev_action=gc.get('prevAction', gc.get('prev_action', '')),
                next_skill=gc.get('nextSkill', gc.get('next_skill', '')),
                cast_by_key=gc.get('castByKey', gc.get('cast_by_key', False)),
                multiplier=info.get('multiplier', gc.get('multiplier', 100)),
                has_control=info.get('has_control', gc.get('has_control', False))
            )
            slots[slot] = tmpl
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
        # 取该槽位配置的第一个技能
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