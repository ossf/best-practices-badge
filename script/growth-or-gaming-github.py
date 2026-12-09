#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""growth-or-gaming-github.py: GitHub API checks for the
growth-or-gaming question (docs/growth-or-gaming-2026.md).

Requires the "gh" CLI, authenticated (gh auth status). Reads the CSV
exports produced by script/growth-or-gaming-dump.sh.

Usage:
  script/growth-or-gaming-github.py sample   [--n 60]
  script/growth-or-gaming-github.py ages     [--n 295]
  script/growth-or-gaming-github.py spotcheck
  script/growth-or-gaming-github.py audit    [--n 150]

Subcommands:
  sample     Random sample of recent ever-passing GitHub projects;
             checks repo existence, forks, activity, language, license.
  ages       Repo age at signup for a larger random sample, plus the
             2024-09 cohort as baseline. Prints an age-distribution
             table.
  spotcheck  Samples repos from the largest recent portfolios and
             probes commit history, contributors, releases, and
             governance files.
  audit      Practice audit: tests four falsifiable "met" claims
             (version tags, CI for static analysis, license file,
             README size) against repo facts.

Results are written to comma-prefixed JSON files for further review.
"""
import argparse
import csv
import gzip
import json
import random
import re
import subprocess
import time
from collections import Counter
from datetime import date

csv.field_size_limit(10**7)
RECENT_DEFAULT = '2026-09-01'


def load(path):
    with gzip.open(path, 'rt', newline='', encoding='utf-8', errors='replace') as f:
        return list(csv.reader(f))


def gh(path):
    r = subprocess.run(['gh', 'api', path], capture_output=True, text=True, timeout=30)
    if r.returncode != 0:
        return None
    try:
        return json.loads(r.stdout)
    except json.JSONDecodeError:
        return None


def repo_path(url):
    m = re.search(r'github\.com/([^/]+/[^/#?]+)', url or '')
    if not m:
        return None
    return m.group(1).rstrip('/').removesuffix('.git')


def recent_passing(rows, idx, recent_cut):
    return [r for r in rows
            if r[idx['created_at']] >= recent_cut
            and r[idx['first_achieved_passing_at']].strip()
            and 'github.com/' in r[idx['repo_url']]]


def load_rows():
    data = load(',projects.csv.gz')
    return data[0], data[1:]


def cmd_sample(args, idx):
    _, rows = load_rows()
    pool = recent_passing(rows, idx, args.recent)
    random.seed(args.seed)
    sample = random.sample(pool, min(args.n, len(pool)))
    print(f"sample: {len(sample)} of pool {len(pool)}")
    out = []
    for i, r in enumerate(sample):
        repo = repo_path(r[idx['repo_url']])
        rec = {'id': r[idx['id']], 'repo': repo, 'joined': r[idx['created_at']][:10]}
        info = gh(f'/repos/{repo}')
        if info is None:
            rec['status'] = 'ERROR'
        else:
            rec.update(status='ok', stars=info.get('stargazers_count'),
                       forks=info.get('forks_count'), language=info.get('language'),
                       created_on_gh=(info.get('created_at') or '')[:10],
                       pushed=(info.get('pushed_at') or '')[:10],
                       fork=info.get('fork'), archived=info.get('archived'),
                       gh_license=(info.get('license') or {}).get('spdx_id'))
        out.append(rec)
        time.sleep(0.15)
        if (i + 1) % 25 == 0:
            print(f"  {i + 1}/{len(sample)}")
    with open(',growth-or-gaming-sample.json', 'w') as f:
        json.dump(out, f, indent=1)
    ok = [x for x in out if x['status'] == 'ok']
    print(f"\nsummary ({len(ok)}/{len(out)} repos exist):")
    print(f"  forks: {sum(1 for x in ok if x['fork'])}, "
          f"archived: {sum(1 for x in ok if x['archived'])}, "
          f"zero stars: {sum(1 for x in ok if x['stars'] == 0)}")
    print(f"  repo created on GitHub since {args.recent}: "
          f"{sum(1 for x in ok if x['created_on_gh'] >= args.recent)}")
    print(f"  pushed since 2026-11: {sum(1 for x in ok if x['pushed'] >= '2026-11')}")
    print("wrote ,growth-or-gaming-sample.json")


def cmd_ages(args, idx):
    _, rows = load_rows()
    pool = recent_passing(rows, idx, args.recent)
    old = [r for r in rows
           if '2024-09-01' <= r[idx['created_at']] < '2024-10-01'
           and 'github.com/' in r[idx['repo_url']]]
    random.seed(args.seed)
    sample = random.sample(pool, min(args.n, len(pool))) + old
    print(f"ages: {len(sample)} repos ({min(args.n, len(pool))} recent + {len(old)} old)")
    out = []
    for i, r in enumerate(sample):
        repo = repo_path(r[idx['repo_url']])
        info = gh(f'/repos/{repo}')
        if info is None:
            continue
        out.append({'id': r[idx['id']], 'joined': r[idx['created_at']][:10],
                    'recent': r[idx['created_at']] >= args.recent,
                    'c': info.get('created_at'), 'f': info.get('fork'),
                    'a': info.get('archived')})
        time.sleep(0.15)
        if (i + 1) % 50 == 0:
            print(f"  {i + 1}/{len(sample)}")
    with open(',growth-or-gaming-ages.json', 'w') as f:
        json.dump(out, f, indent=1)

    def bucket(created, joined):
        if not created:
            return 'unknown'
        days = (date.fromisoformat(joined) - date.fromisoformat(created[:10])).days
        if days < 0:
            return 'negative'
        if days < 30:
            return '<1 month'
        if days < 182:
            return '1-6 months'
        if days < 365:
            return '6-12 months'
        if days < 730:
            return '1-2 years'
        if days < 1825:
            return '2-5 years'
        return '>5 years'

    order = ['<1 month', '1-6 months', '6-12 months', '1-2 years',
             '2-5 years', '>5 years', 'negative', 'unknown']
    for label, pred in [('recent', lambda x: x['recent']), ('old (2024-09)', lambda x: not x['recent'])]:
        sub = [x for x in out if pred(x)]
        c = Counter(bucket(x['c'], x['joined']) for x in sub)
        n = len(sub)
        print(f"\nrepo age at signup, {label} (n={n}):")
        for b in order:
            if c[b]:
                print(f"  {b:>12}: {c[b]:4d} ({c[b] / n:5.1%})")
        print(f"  forks: {sum(1 for x in sub if x['f'])}, archived: {sum(1 for x in sub if x['a'])}")
    print("wrote ,growth-or-gaming-ages.json")


def cmd_spotcheck(args, idx):
    _, rows = load_rows()
    recent = [r for r in rows if r[idx['created_at']] >= args.recent]
    counts = Counter(r[idx['user_id']] for r in recent)
    top = [u for u, _ in counts.most_common(7)]
    random.seed(args.seed)
    out = []
    for uid in top:
        pool = [r for r in recent if r[idx['user_id']] == uid
                and 'github.com/' in r[idx['repo_url']]]
        print(f"\nuser {uid}: sampling 6 of {len(pool)}")
        for r in random.sample(pool, min(6, len(pool))):
            repo = repo_path(r[idx['repo_url']])
            rec = {'user': uid, 'repo': repo, 'joined': r[idx['created_at']][:10]}
            contents = gh(f'/repos/{repo}/contents?per_page=100')
            if contents is None:
                rec['error'] = True
                out.append(rec)
                print(f"  {repo}: ERROR")
                continue
            files = {c['name'].lower() for c in contents if isinstance(c, dict)}
            rec.update(
                readme=any(n.startswith('readme') for n in files),
                changelog=any('change' in n or 'news' in n for n in files),
                security=any('security' in n for n in files),
                contributing=any('contributing' in n for n in files),
                license_file=any(n.startswith(('license', 'copying')) for n in files),
                ci_dir=any(n in ('.github', 'ci', '.gitlab-ci.yml',
                                 'azure-pipelines.yml') for n in files))
            rel = gh(f'/repos/{repo}/releases?per_page=100')
            rec['releases'] = len(rel) if isinstance(rel, list) else -1
            contrib = gh(f'/repos/{repo}/contributors?per_page=100&anon=true')
            rec['contributors'] = len(contrib) if isinstance(contrib, list) else -1
            cr = subprocess.run(['gh', 'api', '-i', f'/repos/{repo}/commits?per_page=1'],
                                capture_output=True, text=True, timeout=30)
            m = re.search(r'page=(\d+)>; rel="last"', cr.stdout)
            rec['commits'] = int(m.group(1)) if m else 1
            out.append(rec)
            print(f"  {repo}: commits={rec['commits']} contribs={rec['contributors']} "
                  f"releases={rec['releases']} readme={rec['readme']} "
                  f"changelog={rec['changelog']} security={rec['security']} "
                  f"contrib={rec['contributing']} lic={rec['license_file']} ci={rec['ci_dir']}")
            time.sleep(0.15)
    with open(',growth-or-gaming-spotcheck.json', 'w') as f:
        json.dump(out, f, indent=1)
    print("\nwrote ,growth-or-gaming-spotcheck.json")


CI_FILES = {'.gitlab-ci.yml', 'jenkinsfile', '.travis.yml', 'azure-pipelines.yml',
            'bitbucket-pipelines.yml', '.circleci', 'makefile'}


def cmd_audit(args, idx):
    _, rows = load_rows()
    pool = recent_passing(rows, idx, args.recent)
    random.seed(args.seed)
    sample = random.sample(pool, min(args.n, len(pool)))
    print(f"audit: {len(sample)} of pool {len(pool)}")
    out = []
    for i, r in enumerate(sample):
        repo = repo_path(r[idx['repo_url']])
        rec = {'id': r[idx['id']], 'repo': repo, 'user': r[idx['user_id']],
               'joined': r[idx['created_at']][:10]}
        contents = gh(f'/repos/{repo}/contents?per_page=100')
        if contents is None:
            rec['error'] = True
            out.append(rec)
            continue
        names = {c['name'] for c in contents if isinstance(c, dict)}
        sizes = {c['name']: c.get('size', 0) for c in contents if isinstance(c, dict)}
        lower = {n.lower() for n in names}
        if r[idx['version_tags_status']] == '3':
            has = bool(gh(f'/repos/{repo}/tags?per_page=1')) or \
                bool(gh(f'/repos/{repo}/releases?per_page=1'))
            rec['version_tags'] = has
        if r[idx['static_analysis_often_status']] == '3':
            wf = gh(f'/repos/{repo}/contents/.github/workflows')
            rec['ci'] = (isinstance(wf, list) and len(wf) > 0) or \
                bool(lower & CI_FILES) or 'ci' in lower
        if r[idx['license_location_status']] == '3':
            rec['license'] = any(n.lower().startswith(('license', 'copying'))
                                 for n in names) or 'licenses' in lower
        if r[idx['documentation_basics_status']] == '3':
            rs = [s for n, s in sizes.items() if n.lower().startswith('readme')]
            rec['doc'] = bool(rs) and max(rs) > 100
        out.append(rec)
        time.sleep(0.1)
        if (i + 1) % 25 == 0:
            print(f"  {i + 1}/{len(sample)}")
    with open(',growth-or-gaming-audit.json', 'w') as f:
        json.dump(out, f, indent=1)
    ok = [x for x in out if not x.get('error')]
    print(f"\nsummary ({len(ok)}/{len(out)} repos checked):")
    for key, label in [('version_tags', 'version tags'), ('ci', 'CI present'),
                       ('license', 'license file'), ('doc', 'README > 100 bytes')]:
        claimed = [x for x in ok if key in x]
        bad = [x for x in claimed if not x[key]]
        print(f"  {label}: claimed in {len(claimed)}, contradicted in {len(bad)}")
        for x in bad:
            print(f"    id={x['id']} {x['repo']} user={x['user']}")
    print("wrote ,growth-or-gaming-audit.json")


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('command', choices=['sample', 'ages', 'spotcheck', 'audit'])
    ap.add_argument('--n', type=int, default=None)
    ap.add_argument('--recent', default=RECENT_DEFAULT)
    ap.add_argument('--seed', type=int, default=12345)
    args = ap.parse_args()
    if args.n is None:
        args.n = {'sample': 60, 'ages': 295, 'audit': 150}[args.command]
    hdr, rows = load_rows()
    idx = {n: i for i, n in enumerate(hdr)}
    {'sample': cmd_sample, 'ages': cmd_ages,
     'spotcheck': cmd_spotcheck, 'audit': cmd_audit}[args.command](args, idx)


if __name__ == '__main__':
    main()