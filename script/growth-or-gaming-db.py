#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""growth-or-gaming-db.py: database-side analyses for the
growth-or-gaming question (docs/growth-or-gaming-2026.md).

Reads the gzipped CSV exports produced by script/growth-or-gaming-dump.sh
and prints summaries. Run "script/growth-or-gaming" for the guided
workflow.

Usage:
  script/growth-or-gaming-db.py [--recent YYYY-MM-DD]

Sections printed:
  1. Monthly project creation counts (growth trend)
  2. Recent-cohort badge achievements vs. a year-old baseline cohort
  3. Gaming signals (duplicate repos/names, missing URLs, blocked users,
     multi-project users, top registrants)
  4. Justification fill rates and the most-repeated justification strings
  5. Baseline-1 cohort statistics
"""
import argparse
import csv
import gzip
import re
import statistics
from collections import Counter
from datetime import datetime

csv.field_size_limit(10**7)


def load(path):
    with gzip.open(path, 'rt', newline='', encoding='utf-8', errors='replace') as f:
        return list(csv.reader(f))


def build_column_map(hdr):
    """Map column names to CSV positions. The dump labels truncated
    text columns 'left' in the header; recover real names positionally
    from db/schema.rb column order."""
    txt = open('db/schema.rb').read()
    m = re.search(r'create_table "projects".*?\n  end\n', txt, re.S)
    allcols = re.findall(
        r'^    t\.(?:string|text|integer|bigint|datetime|boolean|float|'
        r'decimal|numeric|jsonb|json|date|time|uuid|serial)\s+"([^"]+)"',
        m.group(0), re.M)
    tcols = [c for c in allcols if c == 'description' or c.endswith('_justification')]
    ncols = [c for c in allcols if c not in tcols]
    pos, ti, ni = {}, 0, 0
    for ci, h in enumerate(hdr):
        if h == 'left':
            pos[tcols[ti]] = ci
            ti += 1
        elif h == 'id':
            pos['id'] = ci
        else:
            pos[ncols[ni]] = ci
            ni += 1
    return pos, tcols, ncols


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--recent', default='2026-09-01',
                    help='start of the "recent" window (YYYY-MM-DD)')
    args = ap.parse_args()

    data = load(',projects.csv.gz')
    hdr, rows = data[0], data[1:]
    pos, tcols, _ = build_column_map(hdr)

    def g(r, col):
        i = pos[col]
        return r[i] if i < len(r) else ''

    users = {u[0]: u for u in load(',users.csv.gz')[1:]}
    recent_cut = args.recent

    print(f"total projects: {len(rows)}; total users: {len(users)}")

    # 1. Monthly growth
    monthly = Counter(g(r, 'created_at')[:7] for r in rows if g(r, 'created_at'))
    print("\n1. Projects created per month (last 18 months):")
    for m in sorted(monthly)[-18:]:
        print(f"   {m}: {monthly[m]}")

    # 2. Recent cohort vs. baseline cohort
    recent = [r for r in rows if g(r, 'created_at') >= recent_cut]
    baseline = [r for r in rows if '2024-09-01' <= g(r, 'created_at') < '2024-10-01']
    levels = [('passing', 'first_achieved_passing_at'),
              ('silver', 'first_achieved_silver_at'),
              ('gold', 'first_achieved_gold_at'),
              ('baseline-1', 'first_achieved_baseline_1_at'),
              ('baseline-2', 'first_achieved_baseline_2_at'),
              ('baseline-3', 'first_achieved_baseline_3_at')]
    print(f"\n2. Cohorts (recent = created since {recent_cut}):")
    for label, cohort in [('recent', recent), ('2024-09 baseline', baseline)]:
        parts = [f"{sum(1 for r in cohort if g(r, c).strip())} {lv}" for lv, c in levels]
        print(f"   {label}: {len(cohort)} projects, " + ', '.join(parts))

    # 3. Gaming signals
    print("\n3. Gaming signals in the recent cohort:")
    repo_c = Counter(g(r, 'repo_url').strip().lower() for r in recent if g(r, 'repo_url').strip())
    dupes = [(u, c) for u, c in repo_c.items() if c > 1]
    print(f"   shared repo URLs: {sum(c for _, c in dupes)} projects across {len(dupes)} URLs")
    print(f"   missing repo URL: {sum(1 for r in recent if not g(r, 'repo_url').strip())}")
    print(f"   owned by blocked users: "
          f"{sum(1 for r in recent if users.get(g(r, 'user_id'), ['',]*7)[6] == 't')}")
    user_c = Counter(g(r, 'user_id') for r in recent)
    multi = [(u, n) for u, n in user_c.items() if n >= 10]
    bulk_n = sum(n for _, n in multi)
    print(f"   users with 10+ recent projects: {len(multi)} "
          f"({bulk_n} projects, {bulk_n / max(len(recent), 1):.0%})")
    print("   top registrants:")
    for uid, n in user_c.most_common(8):
        u = users.get(uid, [])
        name = u[2] if len(u) > 2 else '?'
        prov = u[1] if len(u) > 1 else '?'
        npass = sum(1 for r in recent
                    if g(r, 'user_id') == uid and g(r, 'first_achieved_passing_at').strip())
        print(f"     user {uid} ({name!r}, {prov}): {n} projects, {npass} ever-passing")

    # 4. Justifications
    print("\n4. Justifications:")
    for label, cohort in [('recent passing',
                           [r for r in recent if g(r, 'first_achieved_passing_at').strip()]),
                          ('2024-09..2025-08',
                           [r for r in rows if '2024-09-01' <= g(r, 'created_at') < '2025-09-01'])]:
        filled = sum(1 for r in cohort
                     if any(g(r, c).strip() for c in tcols if c != 'description'))
        total = sum(sum(1 for c in tcols if g(r, c).strip()) for r in cohort)
        print(f"   {label}: {len(cohort)} projects, {filled} with >=1 justification, "
              f"mean {total / max(len(cohort), 1):.1f}/project")
    passing = [r for r in recent if g(r, 'first_achieved_passing_at').strip()]
    strings = Counter()
    for r in passing:
        for c in tcols:
            s = g(r, c).strip()
            if len(s) > 10:
                strings[(c, s)] += 1
    print("   top repeated (column, justification) among recent passing:")
    for (c, s), n in strings.most_common(8):
        print(f"     {n:4d}x [{c[:35]}] {s[:70]!r}")

    # 5. Baseline-1
    b1 = [r for r in recent if g(r, 'first_achieved_baseline_1_at').strip()]
    b1ids = {g(r, 'id') for r in b1}
    passids = {g(r, 'id') for r in passing}
    print("\n5. Baseline-1 cohort:")
    print(f"   recent ever-baseline-1: {len(b1)}; baseline-1-only (never passing): "
          f"{len(b1ids - passids)}")
    b1only = [r for r in b1 if g(r, 'id') not in passids]
    # Restrict to the baseline-1 controls defined in the criteria file,
    # not all OSPS columns (which also cover baseline-2/3).
    import yaml
    bc = yaml.safe_load(open('criteria/baseline_criteria.yml'))
    def walk(node):
        if isinstance(node, dict):
            for k, v in node.items():
                if k == 'Controls' and isinstance(v, dict):
                    yield from v
                else:
                    yield from walk(v)
    status_cols = [c for c in walk(bc.get('baseline-1', {}))
                   if f'{c}_status' in pos]
    met = na = unmet = unknown = 0
    na_justified = 0
    for r in b1only:
        for c in status_cols:
            v = g(r, f'{c}_status')
            if v == '3':
                met += 1
            elif v == '2':
                na += 1
                jcol = f'{c}_justification'
                if jcol in pos and g(r, jcol).strip():
                    na_justified += 1
            elif v == '1':
                unmet += 1
            elif v == '0':
                unknown += 1
    print(f"   baseline-1-only answers across {len(b1only)} projects "
          f"({len(status_cols)} baseline-1 control columns):")
    print(f"     met={met}, N/A={na} (justified={na_justified}), unmet={unmet}, unknown={unknown}")
    owners = Counter(g(r, 'user_id') for r in b1)
    print(f"   owners: {len(owners)} distinct users for {len(b1)} projects")

    # Same-day timing for recent passers
    def dt(s):
        try:
            return datetime.fromisoformat(s.replace('Z', ''))
        except ValueError:
            return None
    fast = sum(1 for r in passing
               if dt(g(r, 'first_achieved_passing_at')) and dt(g(r, 'created_at'))
               and (dt(g(r, 'first_achieved_passing_at')) - dt(g(r, 'created_at'))).total_seconds() < 86400)
    print(f"\n   recent passing achieved <1 day after signup: {fast}/{len(passing)}")


if __name__ == '__main__':
    main()