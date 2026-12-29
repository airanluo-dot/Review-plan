"""Validate ReviewPlan 0.1.2 handoff tables offline. Does not run product tests."""
import argparse
import csv
from pathlib import Path
from collections import Counter
p = argparse.ArgumentParser(description=__doc__)
p.add_argument('--report', action='store_true')
p.add_argument('--all-passed', action='store_true')
args = p.parse_args()
root = Path(__file__).resolve().parent
def read(name):
    with (root / name).open(encoding='utf-8-sig', newline='') as f:
        return list(csv.DictReader(f))
def check(flag, message):
    if not flag:
        raise SystemExit(message)
old = read('legacy.csv')
cases = read('acceptance.csv')
blocked = {r['旧编号'] for r in old if r['历史状态_1.0_build6'] == 'blocked_environment'}
check(len(old) == len({r['旧编号'] for r in old}) == 107 and len(blocked) == 29, '旧表编号异常')
tasks = ['D'+str(n) for n in range(1,7)] + ['O'+str(n) for n in range(1,11)]
counts = [3,2,3,2,2,1,2,2,1,1,3,2,1,2,3,2]
expected = {t+'-'+str(i) for t,n in zip(tasks,counts) for i in range(1,n+1)}
check(len(cases)==61 and {r['用例'] for r in cases} == expected | blocked, '用例缺失、重复或编号有误')
for row in cases:
    key = row['用例']
    check(row['任务']==('O9' if key in blocked else key.split('-')[0]),key+' 任务不匹配')
    check(all(row[k].strip() for k in ['要求环境','条件与操作','预期']), key+' 缺少场景字段')
    state = row['状态']
    check(state in ('passed','failed','not_run','blocked_environment'),key+' 状态有误')
    if state != 'not_run':
        check(row['实测结果或阻塞原因'].strip() and row['实测环境与版本'].strip(),key+' 缺少环境或说明')
        if state != 'blocked_environment':
            check(row['证据路径'].strip(),key+' 缺少证据路径')
    if args.report or args.all_passed:
        check(state != 'not_run',key+' 未回填')
    if args.all_passed:
        check(state == 'passed',key+' 未通过')
print('表格结构通过，产品实测结果须另行核验。',dict(Counter(r['状态'] for r in cases)))
