'use strict';

// 使用组队功能的示例
console.log('=== 组队功能使用示例 ===\n');

// 假设这是从登录器API获取的数据
const exampleAccounts = [
    {
        Username: '2388984293',
        Password: 'password1',
        Note: 'Eye2i',
        TeamGroup: 'A组',
        TeamSoulPosition: 1
    },
    {
        Username: '3779301156',
        Password: 'password2',
        Note: '山M卡',
        TeamGroup: 'A组',
        TeamSoulPosition: 2
    },
    {
        Username: '4001856552',
        Password: 'password3',
        Note: '耍蓝的7',
        TeamGroup: 'A组',
        TeamSoulPosition: 3
    },
    {
        Username: '18725063760',
        Password: 'password4',
        Note: '特兔兔',
        TeamGroup: 'B组',
        TeamSoulPosition: 1
    },
    {
        Username: '4001923062810',
        Password: 'password5',
        Note: '小熊熊大超人',
        TeamGroup: 'B组',
        TeamSoulPosition: 2
    },
    {
        Username: '135343597989',
        Password: 'password6',
        Note: '春意知几许',
        TeamGroup: 'B组',
        TeamSoulPosition: 3
    },
    {
        Username: '1234567890',
        Password: 'password7',
        Note: '未分组账号',
        TeamGroup: '',
        TeamSoulPosition: 1
    }
];

console.log('1. 账号列表（显示组队信息）:');
exampleAccounts.forEach((acc, idx) => {
    const groupInfo = acc.TeamGroup ? `[${acc.TeamGroup} 位置${acc.TeamSoulPosition}]` : '[未分组]';
    console.log(`   ${idx + 1}. ${acc.Note} (${acc.Username}) ${groupInfo}`);
});
console.log();

console.log('2. 组队分组统计:');
const groups = {};
exampleAccounts.forEach(acc => {
    if (acc.TeamGroup && acc.TeamGroup.trim()) {
        const group = acc.TeamGroup.trim();
        groups[group] = (groups[group] || 0) + 1;
    }
});

Object.keys(groups).forEach(group => {
    console.log(`   ${group}: ${groups[group]} 个账号`);
});
console.log(`   未分组: ${exampleAccounts.filter(acc => !acc.TeamGroup || !acc.TeamGroup.trim()).length} 个账号`);
console.log();

console.log('3. 组队计划（每3人一队）:');
// 模拟createTeamPlan函数
function createTeamPlan(accounts) {
    const plan = {};
    const groups = {};

    // 按分组组织账号
    accounts.forEach(acc => {
        if (acc.TeamGroup && acc.TeamGroup.trim()) {
            const group = acc.TeamGroup.trim();
            if (!groups[group]) {
                groups[group] = [];
            }
            groups[group].push(acc);
        }
    });

    // 为每个分组创建组队
    Object.keys(groups).forEach(group => {
        const groupAccounts = groups[group];

        // 按出战武魂位置排序
        groupAccounts.sort((a, b) => a.TeamSoulPosition - b.TeamSoulPosition);

        // 每3个账号一组
        for (let i = 0; i < groupAccounts.length; i += 3) {
            const team = groupAccounts.slice(i, i + 3);
            if (team.length > 0) {
                if (!plan[group]) {
                    plan[group] = [];
                }
                plan[group].push(team);
            }
        }
    });

    return plan;
}

const teamPlan = createTeamPlan(exampleAccounts);
Object.keys(teamPlan).forEach(group => {
    console.log(`   ${group}:`);
    teamPlan[group].forEach((team, teamIndex) => {
        const memberNames = team.map(member => `${member.Note} (位置${member.TeamSoulPosition})`);
        console.log(`     队伍${teamIndex + 1}: ${memberNames.join('、')}`);
    });
});
console.log();

console.log('4. 日常副本组队流程示例:');
console.log('   步骤1: 所有账号完成功能性模块（如城池赠心、技能灵炼等）');
console.log('   步骤2: 检查组队分组信息');
console.log('   步骤3: 按分组组织账号组队');
console.log('   步骤4: 进入组队副本（每个副本最多3人）');
console.log('   步骤5: 按照出战武魂位置分配战斗角色');
console.log();

console.log('5. 游戏内集成建议:');
console.log('   a. 在游戏脚本中读取账号的组队信息');
console.log('   b. 根据组队信息协调多个游戏窗口');
console.log('   c. 实现组队副本的自动组队功能');
console.log('   d. 根据出战武魂位置选择不同的战斗策略');
console.log();

console.log('=== 示例结束 ===');