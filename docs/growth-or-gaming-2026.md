# The 2026 Growth Surge: Real or Gaming?

<!-- SPDX-License-Identifier: (MIT OR CC-BY-3.0+) -->

**Question:** As of 2026-12-09, participating projects have increased
significantly over the last few months. Does this indicate real growth,
or people gaming the system?

**Short answer:** This appears to be real growth.

We examined the new projects at several
levels (aggregate integrity checks, two GitHub samples, a direct
practice audit of falsifiable claims, a content spot-check of the
biggest new registrants, and a dedicated look at the baseline-1
cohort) and found no evidence of a systemic gaming problem.

The signal most suggestive of gaming is the same-day earned
badge pattern (2,194 of 2,456 recent passers earned the badge within a
day of signup) plus a minority of power users enrolling large
portfolios of real, often AI-assisted repositories. We believe the
evidence rules out fabricated claims at scale: a direct audit that
tested four falsifiable "met" claims against repo facts found one
contradiction in 146 audited repos. We cannot fully distinguish
"projects got better" from "AI builds projects to match the criteria";
see "Why so many same-day badges?" below. Details, numbers, and
methods follow.

## Data sources

We analyzed a snapshot of the production database, pulled locally on
2026-12-09 with `rake pull_production` (a fresh Heroku backup restored
into the development database):

- 15,234 projects and 17,787 user accounts, with all criteria statuses
  and justifications.
- The `project_stats` table (daily site aggregates).
- GitHub repository metadata for sampled projects, via the GitHub API.

Analysis was done with Python scripts over gzipped CSV exports of the
database tables. The export deliberately excludes secrets (no emails,
digests, or tokens). The scripts are recorded in this repository under
`script/growth-or-gaming*`; run `script/growth-or-gaming` with no
arguments for the guided workflow, and each step prints summaries or
where to find more data. Note that all of this data is public, and anyone
could acquire the same data from our website.

For a current, visual view of project counts over time, see the
[project statistics page](https://www.bestpractices.dev/project_stats),
which shows today's counts and is available in whatever natural
language you prefer.

## The growth, quantified

New projects per month:

| Month | New projects | Month | New projects |
|---------|--------------|---------|--------------|
| 2025-07 | 132 | 2026-05 | 332 |
| 2025-08 | 97 | 2026-06 | 344 |
| 2025-09 | 136 | 2026-07 | 456 |
| 2025-10 | 122 | 2026-08 | 403 |
| 2025-11 | 103 | 2026-09 | 718 |
| 2025-12 | 150 | 2026-10 | 1015 |
| 2026-01 | 155 | 2026-11 | 1116 |
| 2026-02 | 185 | 2026-12 (through 12-08) | 577 |
| 2026-03 | 242 | | |
| 2026-04 | 358 | | |

That is roughly a 10x increase in about a year. User accounts grew
from 14,193 (end of May) to 17,811 (2026-12-08). New accounts ran
about 17 per day in May 2026, versus 75-107 per day in June and
November 2026.

We focus on the 3,426 projects created since 2026-09-01 ("recent
projects"), of which 2,456 (72%) have ever achieved the passing badge.
For a historical comparison, a sample a year older (the 91 projects
created in 2024-09) had 23 (25%) ever achieving passing.

Is this gaming? Or real growth? The evidence pointed to real growth.
To gain confidence in that, we identified the strongest arguments for
gaming at scale, then tested each against the data.

## Best arguments for gaming at scale

Here are the strongest observations that could support a "gaming" reading:

1. **Same-day badge achievement.** 2,194 of the 2,456 recent
   ever-passing projects achieved passing within a day of signup (the
   2024-09 cohort: 265 of 433). Historically, fast achievement would
   have been a strong gaming signal.
2. **Concentration.** 38 accounts each registered 10 or more recent
   projects, accounting for 1,123 projects (33% of all recent growth).
   The single largest account has 133 recent projects, 121 of which
   (91%) are ever-passing. The passing rate of bulk registrants (83%)
   exceeds that of everyone else (66%).
3. **A uniform "process maturity" fingerprint.** In a spot-check of 42
   repositories from the seven largest portfolios, the six bulk
   portfolios carried nearly the same full set of governance files in
   almost every repo (README, CHANGELOG, SECURITY, CONTRIBUTING,
   license file, CI; the only systematic exception was CONTRIBUTING,
   missing in all six repos of one portfolio). A control group of
   known, organically-grown repositories (the tox-dev / pypa
   ecosystem) had a much messier profile (SECURITY present in 0 of 6).
   The uniformity across unrelated individuals suggests a shared
   generator or AI-assisted workflow.
4. **New accounts, new projects.** 2,769 of the 3,426 recent projects
   are owned by accounts created since 2026-09-01, so the surge is not
   mostly existing users re-certifying.

## Evidence against gaming at scale

Here's each argument above, tested against the data:

1. **Same-day passing reflects repos that already had the artifacts
   when they joined, plus the review-and-save flow.** Spot-checking
   the repos behind these projects (below) shows they had the artifacts
   the criteria check (releases, CI, changelogs, security policies) by
   the time they joined, even when the repos themselves were only days
   old. Most of these are young repos rather than long-standing ones
   (see the age distribution under "Why so many same-day badges?"),
   but the artifacts existed at certification time. Also note that
   criteria are only filled in when a person reviews and *saves* a
   set, and imperfect baseline/metal overlaps are never auto-filled;
   the save step is a human quality gate.
2. **The concentration is real maintainers with real portfolios.** The
   largest portfolios belong to identifiable people certifying their
   own repositories: the tox-dev Python packaging ecosystem,
   netresearch (TYPO3), ONAP, and the Victron Venus OS ecosystem.
   Sampled repos in these portfolios have genuine commit histories
   (7 to 1,175 commits), real contributors (up to 84-100 on established
   projects), and real release histories. This is bulk adoption, not
   fake projects.
3. **The fingerprint is template-generated substance, not fabricated
   claims.** The badge is self-certified, and the criteria are
   objectively checkable: the repos really do contain the files,
   releases, and CI that the criteria verify. Some portfolios are
   likely AI-generated or AI-assisted end to end, which may make the
   certified "process maturity" shallower than community-earned
   maturity, but the claims themselves are verifiable. Perhaps this dilutes
   signal quality, but only at the margins; it is not gaming in the sense of
   false self-certification.
4. **Aggregate integrity checks are clean.** Across all 3,426 recent
   projects: only 6 lack a repository URL; only 4 share a repository
   URL with another recent project; 0 are owned by blocked accounts;
   duplicate names are limited to generic placeholders ("app",
   ".github"). Justifications are present on every recent passing
   project (mean 78 per project, versus ~25 for older cohorts,
   consistent with claiming more criteria), and the most-repeated
   justification strings are the platform's own proposed answers for
   criteria it can answer definitively ("Repository on GitHub, which
   uses git..."), not user copy-paste.

## Why so many same-day badges?

Most passing badges (2,194 of 2,456, about 89%) were earned the same
day the project signed up. This is the data point that would most
reasonably make a skeptical reader suspect gaming.

Three explanations fit the observations:

1. **Mature projects joining late.** Many repositories had releases,
   CI, changelogs, and security policies for years before anyone
   registered them. If the artifacts already exist, the badge can be
   earned the day of signup. This is a minority of the recent wave,
   though: see the age distribution below.

2. **AI-assisted creation aimed at the criteria.** This is the best
   fit for the repo-age data. We measured repo age at signup for 295
   random recent passers (plus the 81-repo 2024-09 cohort as a
   baseline):

   | Repo age at signup | Recent (n=295) | 2024-09 cohort (n=81) |
   |--------------------|----------------|-----------------------|
   | <1 month | 47.8% | 19.8% |
   | 1-6 months | 25.4% | 19.8% |
   | 6-12 months | 11.2% | 6.2% |
   | 1-2 years | 3.4% | 14.8% |
   | 2-5 years | 6.8% | 19.8% |
   | >5 years | 4.7% | 19.8% |

   73% of recent passers certify repos younger than 6 months, versus
   40% in 2024, and the old end of the distribution is much thinner
   (about 12% of recent repos are over 2 years old, versus about 40%
   in 2024). The recent sample also has almost no forks (2) or
   archived repos (0), while the 2024 cohort had 9 forks and 6
   archived. This is consistent with brand-new projects being created
   *and* certified immediately, which is what an AI-assisted
   build-then-certify workflow would produce. It is also plausible
   that AI systems are reading the public criteria and updating
   projects to match them; the badge criteria are public and
   machine-readable, so this is an obvious workflow for an AI
   assistant.

3. **Fabricated claims.** The data does not support this at scale.
   Spot-checks found the artifacts the criteria verify (releases, CI,
   licenses, governance files). Justifications for the hard criteria
   are overwhelmingly project-specific: of 2,456 vulnerability-
   reporting justifications, 2,430 are unique, and they name real
   reviewers ("Two people review, merge and approve releases
   (`vstantch`, `ceoofcyber`, both code owners ...)") or the project's
   actual toolchain ("Ruff, strict mypy, Bandit and CodeQL run on
   every push."). Fabrication at scale would look like repeated
   boilerplate; it does not. And in the direct practice audit below,
   we found 1 contradicting claim out of hundreds of checked claims.

The age distribution puts explanation 1 in the minority and
explanation 2 in the majority. Within explanation 2, we cannot
distinguish from the outside between "projects improved with AI help"
and "AI wrote to match the criteria". It's not clear we need to:
both produce truthful certifications. The difference only matters if
you think "AI wrote code and documentation to meet the criteria"
cheapens the badge. We do not, for two reasons.
First, the criteria measure observable
practices, and a project that adopts them with AI help still practices them.
Second, the alternative, trying to detect and exclude
AI-assisted compliance, would require policing *how* projects improve,
which the badge has never claimed to do.

## Practice audit: do claims match repo facts?

The strongest test of "is this gaming?" is to pick criteria where a
lie would be detectable by examining the repo, and check. We sampled
150 random recent ever-passing projects (146 with accessible GitHub
repos) and tested four falsifiable claims against the GitHub API:

| Claim ("met") | Checked against repo | Claimed met | Contradicted |
|---------------|----------------------|-------------|--------------|
| Version tagging | Repo has at least one tag or release | 132 | 0 |
| License location | License-like file at repo root | 146 | 0 |
| Documentation basics | README present and over 100 bytes | 144 | 0 |
| Static analysis runs often | CI configuration exists in repo | 145 | 1 |

The single contradiction: project 15442
(Linux-Server-Setup-Script, user
[58074](https://www.bestpractices.dev/users/58074)) claims "Static
analysis runs on every pull request and every push to main; the
security scans also run nightly," but the repo contains four files
(`.gitignore`, `LICENSE`, `README.md`, and one bash script) and no CI
configuration of any kind. GitHub Actions and GitLab CI both require
in-repo configuration files, so the claim is not supported by the repo
as it stands. That user registered 6 projects, all in October 2026,
all passing the day they joined. One bad apple in a 146-repo audit is
an isolated case, not a systemic problem, and it is exactly the kind
of case the audit is designed to surface.

Caveats: we checked observable artifacts, not operational truth (a
workflow file can exist and never run, and workflows can be deleted
after passing); and only four criteria are externally auditable this
way. Most criteria involve human processes that leave no clean
digital trace.

## Random GitHub sample

We drew a random sample of 60 recent ever-passing projects with GitHub
repositories and checked each against the GitHub API:

- 58 of 60 repositories exist (1 was deleted or made private after
  joining, 1 was rate-limited).
- 0 are forks; 0 are archived; none are empty placeholders.
- 58 of 60 have push activity since 2026-11-01; all have a real
  primary language; nearly all have an OSI-style license on GitHub.
- 33 of 60 repositories were themselves created on GitHub since
  2026-09: genuinely new projects joining alongside the badge. The
  rest are established repositories (some from 2017) getting certified
  for the first time. A larger 295-repo sample quantifies this
  distribution; see the age table under "Why so many same-day
  badges?".
- 25 of 60 have zero stars, which is the normal long tail of FLOSS.

## Content spot-check of the largest portfolios

For the seven largest portfolios (41 to 133 recent projects each), we
sampled 6 repositories each (42 total) and probed for substance: commit
count, contributors, releases, and presence of README, CHANGELOG,
SECURITY, CONTRIBUTING, license file, and CI configuration. Every
sampled repository has a genuine commit history, and most have release
activity.
Two portfolios stand out as unambiguously high-quality: the Victron
Venus OS ecosystem projects (200+ commits, 4-5 contributors, 100
releases each), and the tox-dev portfolio, which doubles as our control
group.

### The top portfolios, by name

So that anyone can check this further, here are the eight largest
recent portfolios. We protect user email addresses carefully, but user
IDs and names are public (the names were provided by the users as their
public identifier), so linking to the profile pages is fine.
Each link goes to the user's page on bestpractices.dev, where you can
see all of their projects:

| User | Name | GitHub account(s) | Recent projects | Ever-passing |
|------|------|-------------------|-----------------|--------------|
| [49961](https://www.bestpractices.dev/users/49961) | Sebastien Rousseau | sebastienrousseau | 133 | 121 |
| [58275](https://www.bestpractices.dev/users/58275) | Mike Frilot | mcp-tool-shop-org | 115 | 115 |
| [56922](https://www.bestpractices.dev/users/56922) | Vladimir Mikhalev | heyvaldemar | 104 | 104 |
| [48850](https://www.bestpractices.dev/users/48850) | Miroslav Sotek | anulum | 81 | 66 |
| [49941](https://www.bestpractices.dev/users/49941) | alvit | victron-venus, ha-homelab, 4alvit | 66 | 59 |
| [46504](https://www.bestpractices.dev/users/46504) | Sebastian Mendel | netresearch | 59 | 0 |
| [62157](https://www.bestpractices.dev/users/62157) | Daniel G. Cosenza | dgcosenza | 44 | 44 |
| [56813](https://www.bestpractices.dev/users/56813) | Bernat Gabor | tox-dev, pypa | 41 | 35 |

Note that user 46504 (netresearch, a TYPO3 company) registered 59
projects but none has ever achieved passing: that is a company working
through the criteria, not badge farming. Together these eight accounts
account for 643 of the 3,426 recent projects (19%).

## The baseline-1 cohort

Because baseline-1 uses a separate criteria set (OSPS controls) and N/A
answers are the most likely escape hatch for gaming, we checked the 53
recent projects that achieved baseline-1 but never passing:

- Their answers: 1,218 met, 54 N/A, 0 unmet, 0 unknown. Nobody slipped
  anything through unmet.
- All 54 N/A answers carry individual, project-specific justifications
  (e.g., "The project consists of a single repository", "no
  dependencies: plain PowerShell scripts", "No release has been made
  yet"), one in Japanese. Median 1 N/A per project out of 24 controls;
  maximum 5.
- 51 of the 53 repositories exist on GitHub and are active. The cohort
  includes established projects like Macro-Deck (2,065 stars),
  libpqxx (1,369 stars), and karpenter-provider-gcp (339 stars).
- Ownership is much less concentrated than passing: 194 distinct users
  for the 310 baseline-1 projects, and only 91 of those 310 come from
  users with 5+ projects.

Baseline-1 adoption is growing (310 recent projects, versus 14 in
all of 2024-09 to 2025-08), but currently it is small next to passing.
It's reasonable to expect that it will grow larger in the days ahead.

## Interpretation

The surge is dominated by two real phenomena:

1. **Ordinary long-tail adoption.** Two-thirds of recent projects
   (2,303 of 3,426) come from users with fewer than ten projects, and
   45% from users with exactly one. These are real repositories of
   every size, and most are young: 73% of recently-passing repos were
   created within 6 months of certification.
2. **Power-user portfolios.** About a third of recent growth comes from
   a few dozen enthusiastic maintainers enrolling entire organizations
   of repositories, many with AI-assisted documentation and process
   files. The claims are verifiable and the repos are real and
   maintained, but some of this growth reflects template-generated
   maturity rather than earned community practice.

## Limitations

- This is a point-in-time snapshot (2026-12-09); badge levels can be
  lost, so "ever achieved" counts slightly overstate current status.
- The GitHub samples are 60, 42, 146, and 295 repositories across the
  different checks; they support conclusions about scale ("systemic
  or not"), not about every project.
- Self-certification means we can verify claims against artifacts, not
  judge whether artifacts represent good faith effort. The
  review-and-save flow is the current quality gate for that, and the
  practice audit checks observable artifacts rather than operational
  truth (see its caveats).
- The hard-criteria justification check shows project-specific text,
  which is evidence of engagement with the repo, not proof of
  correctness. A plausible-sounding justification and an accurate one
  are hard to tell apart from the outside.

## Conclusion

We see no systemic gaming. The increase in participating projects is
real: the projects exist, the repos are real and maintained, the
criteria answers are consistent with the repositories, the practice
audit found one contradicting claim in 146 audited repos, and the
baseline-1 answers are individually justified.

A skeptical reader may still weigh the same-day pattern and the AI-assisted
template fingerprint more heavily than we do; that is a judgment about
what the badge should measure, not a dispute about the data. What the
data does not support is the idea that people are falsifying claims to
farm badges at scale. The one contradiction we found (project 15442)
shows the failure mode exists and is detectable; if it recurs at higher
volume, the response would be individual project review, not a change
to the program. If signal dilution ever becomes a concern, a criterion
that is hard to template (for example, requiring evidence of external
users or third-party contributions) would be the cheap lever; we do not
believe that is warranted today.

## Note on AI assistance

Much of the work behind this report, including the data extraction,
the analysis scripts, and the first drafts of the text, was done by
the AI model `qwen4-35b-a3b` running locally, under the direction and
review of the project maintainer David A. Wheeler. The conclusions and
the judgments about what to disclose are his. The analysis is
reproducible: it uses public data (the production database snapshot
and the GitHub API) and the methods described above.
