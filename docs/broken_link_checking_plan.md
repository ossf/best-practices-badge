# Broken-link checking: confirm before acting

Link-checking is potentially powerful, and we want to do it.
Andrew developed an approach (thank you!). However, after reviewing it,
David had some concerns. He is thinking about *starting* from that work
but changing it further, as described below.

This is the design for reworking the broken-link checking in pull
request [#3170](https://github.com/ossf/best-practices-badge/pull/3170)
(branch `pr3101-link-checks`) before we merge it. Phase 1 is now
implemented (`ProjectLinkChecking`, `LinkFailureState`, and
`LinkChecker`); phase 2 isn't. Where the code differs from the original
plan, this document has been updated to match, and
"Implementation notes" (at the end) lists the differences.

Written 2026-12-15 by Claude Code. It's ridiculously detailed, but
the idea is to make it clear.

## Why we propose changing it

As written, #3170 acts on a single failed check:

* The first failure writes a `(grace)` marker into the owner's
  justification text, starts a 14-day grace period, and queues a
  warning email.
* The checker treats every 4xx other than 429 as a permanent failure,
  with no retries. Bot protection (e.g., a 403 from Cloudflare), a 401,
  or a briefly missing file all count as "broken".
* The check after a form save makes one attempt with a 3-second timeout
  and can also queue the email.
* The send-time re-check usually runs shortly after the batch check, so
  it only filters out momentary blips. If a site is down for a few days,
  the owner still gets emailed.
* A broken `homepage_url` gets its marker in `homepage_url_justification`,
  a legacy field that no form shows, so the owner can neither see nor
  fix it.

Web sites go down for days, misconfigurations make files briefly appear
gone, and some hosts refuse automated requests. We shouldn't publicly
mark a project's evidence as broken, or email its owner, until we've
seen a link fail repeatedly over a period of time. We also must never
email an owner who hasn't allowed it, and never send the same warning
twice (see [warning_failures.md](warning_failures.md) for what happens
when notification bookkeeping goes wrong).

In addition, modifying justifications to include information on
temporary problems is distracting.

## Summary of the proposed design

* Each check of a URL gives one of three results: OK, FAIL, or
  INCONCLUSIVE. Only FAIL counts against a link.
* The periodic batch always checks the project's `homepage_url` and
  `repo_url`.
* The periodic batch checks URLs in justifications only for criteria
  marked Met or N/A, where a dead link matters. This reduces effort on
  our end and reduces unnecessary complaints to owners. The check after
  a save covers everything, since the owner is right there.
* Failure state lives in a new JSON column. Nothing is visible until
  a URL reaches Final. Then we don't interfere with justification text
  when something is only a temporary phenomenon.
* A URL becomes *Confirmed* only after failures on several different
  days, spread over several days, with no success in between. Only then
  do we send one warning email (if the owner allows it) and start the
  grace period.
* If it still fails when the grace period ends, it becomes *Final*:
  * a URL in a justification gets one broken-link marker there, and Met
    becomes `?`. This is the only time we modify the owner's text;
  * a `homepage_url` or `repo_url` gets a broken-link indicator next to
    the field on the form. We never change those fields.
* Any success at any point silently forgets the failures.
* After Final, we never warn about that URL again: a marked URL isn't
  checked again for that criterion, and a Final `homepage_url` or
  `repo_url` keeps its entry, so it can't start a new cycle.

## Classifying a single check

`LinkChecker` keeps its internal retries within one check (default 2
retries). After a host times out on every try, its other links in the same
project get only one try each, so one dead site doesn't use up the
project's time (`LINK_CHECK_MAX_DURATION`). The final result of a check is:

| Result | Responses |
| ------ | --------- |
| OK | 2xx after following redirects, unless it's a bot challenge |
| FAIL | 404 or 410, unless asking again with a browser-like user agent gets the page; no answer at all (timeout, DNS failure, connection refused or reset, or TLS error); a URL we refuse to fetch because it's invalid or its host name has a private address; a redirect to a URL that's invalid (even after percent-encoding its invalid characters), local, or private |
| INCONCLUSIVE | a local URL (`localhost`, `.local`, or a private or loopback address); a page whose 404 is known to tell us nothing (`KNOWN_INCONCLUSIVE_URLS`); a bot challenge sent with 2xx; every other 4xx or 5xx; too many redirects or a redirect loop; a redirect with no `Location`; no answer from a site that has only IPv6 addresses; an error in our own DNS lookup; our own time budget for the run ran out before we checked it; a URL we still can't parse after normalizing it |

The principle is that **we must not take away a badge merely because we
couldn't get an answer**. An error response other than 404 or 410 shows
that the server exists but won't serve *us* (e.g., because of bot
protection, authentication, or rate limiting). Bot blockers use many
codes, so we list the few codes that mean "not there" instead of trying
to list all the ones that don't:

* **Cloudflare** adds the header `cf-mitigated: challenge` to its
  challenge pages (we've seen it with 403).
* **Anubis** sends 200 by default for both challenges and denials, and
  each site can choose other codes. Its challenges set a cookie whose name
  includes `anubis-cookie-verification`; its denials don't.
* **AWS WAF** adds the header `x-amzn-waf-action`, and sends 202 for a
  challenge and 405 for a CAPTCHA.

A 404 or 410 means that the page isn't there, even if the site uses bot
challenges. In theory a site could have Anubis send 404 with every
challenge, but none of these systems normally does that. We checked 100
projects' links on 2026-12-29, and found these cases where a 404 or 410
was misleading:

* **GitLab** answers 404 for a project's issue list unless we ask for
  HTML, so we send an `Accept` header that does.
* **git.libreoffice.org** answers 410 if the user agent doesn't look like
  a browser's. Other sites may do something similar, so after any 404 or
  410 we ask once more with a user agent that starts with `Mozilla/5.0`
  but still names us. If that gets the page, the result is OK. Anything
  else, even a bot challenge, leaves it a FAIL. We don't start with that
  user agent because Anubis's default rules challenge it. We don't use it
  after other refusals (e.g., 403), because that would be evading a block.
* **GitHub** answers 404 for pages that only a project's maintainers can
  see (e.g., `/security/code-scanning`), so those are in
  `KNOWN_INCONCLUSIVE_URLS`. GitLab does the same (e.g., for
  `/-/security/dashboard`), so they are too. Add other such cases there.

The cost is that a site that returns, e.g., 500 forever is never marked
broken. We retry a 5xx within one check, since it's often brief.
We don't retry 429 within a check, and after a host returns 429 we stop
sending it requests for the rest of the run (see "The batch").

No answer at all is still a FAIL, because that's how a dead site usually
looks. If any try within the check got a 5xx, though, the site exists, so
the result is INCONCLUSIVE. (An overloaded site can do both.) A firewall that silently drops our requests looks the same, but
it takes weeks of failures without one success before we act.

We use a site's IPv4 addresses if it has any, and IPv6 only if it doesn't
(see `CachedDnsResolver`). Heroku says that
["IPv6 is unsupported in the Cedar generation of Heroku"](https://devcenter.heroku.com/articles/http-routing),
and where IPv6 doesn't work, trying it can use up the whole time limit.
For the same reason, no answer from an IPv6-only site is INCONCLUSIVE: it
may be our network's fault.

We never *fetch* a local or private URL (that's the SSRF protection). If
the URL itself is local, e.g., `http://localhost:3000`, it's
INCONCLUSIVE, because it's normally part of an instruction ("start it,
then open...") instead of evidence. If a public-looking URL turns out to
be private (by its DNS address or a redirect), nobody on the internet can
use it, so it's a FAIL like any other unreachable link.

We check exactly the links readers see: we render each justification the
same way its page does (`MarkdownProcessor.render`) and use the links in
the result. So, e.g., we don't check a URL in backticks, since it isn't a
link.

An unparsable URL is different: the fault may be ours. Our validity check
(`INVALID_URI_CHARS`) is stricter than browsers, rejecting non-ASCII
characters (e.g., in a home page URL). So before checking, we normalize
the URL: convert a non-ASCII host name to ASCII with IDNA and
percent-encode non-ASCII characters in the rest. Then, e.g.,
`https://例え.jp/` is checked normally. Only a URL we still can't parse after that is INCONCLUSIVE.

Normalization also **removes any fragment** (the `#...` part). HTTP
clients never send the fragment to the server, so `https://x/doc#FOO`
and `https://x/doc#BAR` are the same request. Removing it means they
share one fetch, one cache entry, and one `pending_findings` entry, and a
broken-link marker for one covers the other. (A site that routes pages
by fragment, e.g., `#/guide`, is checked by its base page; the server
never sees the fragment either way.)

Implementation in `app/lib/link_checker.rb`:

* `classify_response`: return `:not_there` for 404 and 410 (a `:fail`
  if `confirm_not_there` doesn't get the page), and
  `:inconclusive` for other error responses (after retries, if 5xx).
* Rename the result `:skipped` to `:inconclusive` throughout (its
  meaning is "couldn't tell"), and `:broken` to `:fail`. `url_status`
  returns `:ok`, `:fail`, or `:inconclusive`.
* `CACHEABLE_STATUSES` becomes `%i[ok fail]` (today `%i[ok broken]`);
  we never cache `:inconclusive`.
* New `LinkChecker.normalize_url(url)`: remove the fragment, IDNA-encode
  the host, and percent-encode other non-ASCII characters; return `nil`
  if the result still doesn't parse. `url_status` checks the normalized URL, returning
  `:inconclusive` when it's `nil`.
* Local URLs return `:inconclusive`, and SSRF-blocked URLs and redirects
  to local or private ones return `:fail`, all without a request to them.

**Everything uses the normalized URL:** the per-run and shared caches
(`status_cache_key`), the keys of `pending_findings`, the "URLs in use"
comparisons, and deciding whether a broken-link marker covers a URL.
The marker itself records the URL as the owner wrote it.

**Caches:** the batch keeps its own per-run cache (`link_cache` in
`check_projects_links`) and must never read the 2-hour shared cache
that the check after a save uses. Save-time results come from a single
3-second attempt, which is too weak to count as batch evidence.

## Data

One migration. The PR's migration
`db/migrate/20261101230000_add_broken_link_notification_fields.rb` hasn't
been run on any shared database (it isn't on `main`), so we edit it in
place instead of adding another. If you ran an earlier version of it,
redo it locally. Roll it back *before* switching to the new code (e.g.,
`rails db:migrate:down VERSION=20261101230000`), because the edited
file names different columns. Rolling it back drops
`last_link_check_at` and so the rotation index from
`20261212000000_add_link_check_order_index.rb`, so roll that one back
first. Then switch and run `rails db:migrate`. Do the same with
`RAILS_ENV=test`. Resetting the database also works.

Columns on `projects` after the change:

| Column | Type | Meaning |
| ------ | ---- | ------- |
| `last_link_check_at` | `datetime` | unchanged: when the rotation last checked the whole project |
| `pending_findings` | `text` (JSON), `NULL` = none | **new:** findings not yet acted on, by kind; for now only per-URL link state (below) |
| `recheck_due_on` | `date`, `NULL` = nothing due | **new:** earliest `recheck_on` across entries |
| `unreported_broken_link_warning` | `integer`, default 0, not null | **new:** 1 if a Confirmed URL needs a warning; the flag the sending loop selects on |
| `broken_link_notification_send_attempts` | `integer`, default 0 | unchanged: failed delivery attempts for the pending warning |
| `last_broken_link_warning_sent_at` | `datetime` | **new:** when the last warning was sent |

`pending_broken_link_notifications` (text JSON) goes away; what to send
is derived from `pending_findings`.

Indexes:

* partial index on `recheck_due_on` `WHERE recheck_due_on IS
  NOT NULL`, so finding due re-checks is cheap;
* partial index on `id` `WHERE unreported_broken_link_warning > 0`, replacing
  `index_projects_on_pending_broken_link_notifications`;
* the existing rotation index from
  `20261212000000_add_link_check_order_index.rb` is unchanged.

In `Project::BOOKKEEPING_FIELDS`, add the new columns and remove
`pending_broken_link_notifications`, so they're kept out of public output
and writing them doesn't count as a user edit. `pending_findings` is never
included in project JSON.

`pending_findings` is a JSON object with one key per kind of finding,
so later checks (e.g., for pages that crash) can keep their own state
here without acting on it at once. Link checking reads and writes only
`"links"`, which maps each URL to its state, with dates as ISO 8601
strings:

```json
{
  "links": {
    "https://example.org/docs/contributing.html": {
      "first_failed_on": "2026-12-01",
      "last_failed_on": "2026-12-07",
      "failures": 3,
      "recheck_on": "2026-12-10",
      "confirmed_on": "2026-12-07",
      "notified_on": "2026-12-08"
    }
  }
}
```

It's `NULL`, not `{}`, when there's nothing, which is the usual case and
costs nothing to store. Only links have re-checks so far; a new kind
with its own re-checks must fold its dates into `recheck_due_on`.

`confirmed_on`, `notified_on`, and `final_on` (only for `homepage_url`
and `repo_url`) are absent until they happen. `recheck_on` is when the
entry is next due for a re-check. Keys are normalized URLs (no
fragment), not fields, because one URL can appear in several places and
has a single status.

Only the app writes this column, but read it defensively: an entry with
a missing or unparsable date is dropped, and the map is capped at
`LinkFailureState::MAX_ENTRIES` (200) entries. URLs come only from the
project's own fields, so the cap is a backstop.

**Locking.** Every change to `pending_findings` (from the batch, the
send-time re-check, or a save) is a read-modify-write, and as a
bookkeeping column it bypasses `lock_version`. So each one runs in a
transaction that first locks the row (`SELECT ... FOR UPDATE`, as
`reload_broken_link_notification_fields` does today), re-reads the
project (its current URLs, statuses, justifications, and
`pending_findings`), applies the change, and writes. Otherwise two writers
could silently undo each other, e.g., a recovery cleared by one process
and the failure re-added by another.

## Where URLs come from

There are two kinds of URL, handled differently at Final:

* **Justification URLs:** URLs in a criterion's justification text,
  excluding URLs inside broken-link markers. This covers every series,
  including baseline. At Final we mark the justification, which the
  owner can see and edit.
* **Base URLs:** the project's `homepage_url` and `repo_url` fields.
  These appear on every form (`_form_basics.html.erb` is rendered by the
  passing, silver, gold, and baseline forms, in view and edit modes), but
  they have no justification we can mark. At Final we show an indicator
  next to the field instead (see "Showing broken base URLs").

Today's PR treats `homepage_url` as its own unit with a status and
justification, writing into `homepage_url_justification` and
`homepage_url_status`. Those are legacy fields that no form shows and
only `Chief` writes; `repo_url` has no such fields at all. It also
attaches the base URLs to `sites_https` and `repo_public`, but those are
passing-level criteria: the baseline series doesn't have them, a
baseline-only project may leave them `?`, and changing them wouldn't
affect its baseline badge. So:

* Base URLs aren't attached to any criterion. `urls_for_criterion` uses
  only the justification text.
* We never change `homepage_url`, `repo_url`, or the legacy fields.
* Revert #3170's addition of `homepage_url_status` and
  `homepage_url_justification` to `Chief::ALLOWED_FIELDS`
  (`app/lib/chief.rb`).

**URLs in use.** A URL is *in use* if it's:

* the current `homepage_url` or `repo_url`; or
* in the justification of a criterion whose status is Met or N/A, and
  not already covered by a broken-link marker in that justification.

The batch checks only URLs in use. A dead link in an Unmet or `?`
criterion doesn't change anything. A URL that's both a base URL and a
justification URL (e.g., a justification citing the homepage) has one
entry; Final handles both roles.

## Showing broken base URLs

In `_form_basics.html.erb`, next to `homepage_url` and `repo_url`, show
a broken-link indicator (`🔗💥` and a short localized note with the date
it was first found failing) when the field's current URL has an entry
with `final_on`. Show it in both view and edit modes: it's public
information and helps readers too. That's the only new display code.

Because the indicator appears on pages the CDN caches, purge the
project's CDN data whenever an entry gains `final_on` or a `final_on`
entry is deleted.

## States and transitions

Each URL in use is in one state:

* **None:** no entry. The normal case.
* **Suspect:** has `first_failed_on`, `last_failed_on`, `failures`, and
  `recheck_on`. Invisible to everyone.
* **Confirmed:** also has `confirmed_on` (and `notified_on` once the
  warning is handled). The grace period is running. Still invisible on
  the site.
* **Final:** for a justification URL, the broken-link marker is in each
  justification that used it, and its entry is gone unless it's also a
  base URL. For a base URL, the entry stays with `final_on` set, and the
  form shows the indicator.

Batch transitions (`today` is the run's date):

| State | OK | INCONCLUSIVE | FAIL |
| ----- | -- | ------------ | ---- |
| None | stay None | stay None | → Suspect: `first_failed_on = last_failed_on = today`, `failures = 1`, `recheck_on = today + R` |
| Suspect | delete entry (→ None) | `recheck_on = today + R` | if `today > last_failed_on`: `failures += 1`, `last_failed_on = today`. Then if `failures ≥ K` and `today − first_failed_on ≥ D`, → Confirmed; otherwise `recheck_on = today + R` |
| Confirmed | delete entry (→ None); no email | before `confirmed_on + G`: `recheck_on = min(today + R, confirmed_on + G)`; on or after it: `recheck_on = today + R` | if `today < confirmed_on + G`: `last_failed_on = today`, `recheck_on = min(today + R, confirmed_on + G)`; otherwise → Final |
| Final (base URL) | delete entry (→ None); indicator disappears | `recheck_on = today + S` | `recheck_on = today + S` |

Rules that apply in every state:

* **A failure counts only on a later day than the previous counted
  failure** (`today > last_failed_on`). Another failure on the same day
  changes nothing. So K counted failures are always K different days.
* **Any batch success clears the entry**, and so do successes from the
  send-time re-check and the check after a save. Recovery never emails.
* **Only the batch counts failures.** Failures from the send-time
  re-check and the check after a save never create or advance entries.
* **URLs no longer in use are dropped** whenever we apply results for a
  project (removed, edited, now covered by a marker, or now only in
  criteria that aren't Met or N/A).
* **Stale entries expire.** A Suspect or Confirmed entry with no counted
  failure for `S` days (`today − last_failed_on ≥ S`) is deleted. This
  stops a URL that failed once and then returns only INCONCLUSIVE results
  (e.g., a 403 from bot protection) from being re-checked forever. We
  give the owner the benefit of the doubt. Final base-URL entries never
  expire: if they did, the next failure would start a new cycle and a
  second warning email.
* **After INCONCLUSIVE, wait R days**, the same as after a failure, not
  until tomorrow. The most likely cause of many INCONCLUSIVE results at
  once is a host rate-limiting *our* traffic (e.g., GitHub returning
  429), and retrying daily would add traffic to the host that's
  throttling us and keep it happening. Waiting also limits each entry to
  about S / R (10) attempts before it expires, so INCONCLUSIVE entries
  can't fill the re-check queue. The cost is slightly slower progress
  for a URL whose site briefly refused us.
* **Final happens only on a FAIL in the current run**, never on stale
  data or an INCONCLUSIVE result.
* Whenever `pending_findings` is written, `recheck_due_on` becomes the
  earliest `recheck_on` across entries. If the map is empty, both columns
  become `NULL`.

### Entering Confirmed

* Set `confirmed_on = today`, `recheck_on = min(today + R, confirmed_on + G)`,
  and `unreported_broken_link_warning = 1`.
* No change to any text or status, and nothing visible on the site.

### Sending the warning

Reuse the existing sending loop (`send_broken_link_notifications` in the
`reminders` task, with its cap, attempts, and the outcome vocabulary
from [warning_failures.md](warning_failures.md)), selecting on
`unreported_broken_link_warning`:

* Collect the project's entries that have `confirmed_on` but no
  `notified_on`. If there are none, clear the flag; that's the normal
  result after recovery.
* Re-check those URLs. Delete the entries of any that now succeed. If
  none remain, clear the flag without sending. (Failures here don't
  count; see the rules above.)
* If the owner doesn't have `important_notifications?` set, or
  `deliverable_email?` is false: **don't send**, and leave the flag
  pending (the loop's existing `:suppressed` outcome), so an owner who
  turns notifications back on is still told. The grace period continues.
* Otherwise send **one** email listing every remaining URL, with the
  criteria or fields it's in (up to 10), its first failure date, and the
  date on or after which we'll mark it failed if it's still broken
  (`confirmed_on + G`). On success, set
  `notified_on` and clear the flag in the same write. On failure, use the
  existing attempts and retry policy.

Because `notified_on` is set when we send, nobody is warned twice about
the same URL, and opted-out owners are never emailed.

### Entering Final

All of this happens in the locked transaction described under "Data",
on freshly reloaded data.

For each criterion whose justification contains the URL outside a
marker, whatever its status (so the skip rule covers every place it
appears):

1. Decide if the justification still counts (`answer_lost?`). It does if
   it cites another link that we haven't marked broken. It also does if
   `BADGEAPP_BROKEN_LINK_ONLY_IF_URL_REQUIRED` is `true` and the criterion
   doesn't require a URL.
2. Add the broken-link marker with the date of the first failure: at the
   end if the justification still counts, and otherwise at the start.
3. If the justification no longer counts and that criterion's status is
   Met, change it to `?`. Leave N/A, Unmet, and `?` as they are. (`?` is honest: we've lost the evidence;
   we haven't shown the project fails the criterion. It also counts as
   not met for the badge, the same as Unmet.)

Then:

1. If the URL is the current `homepage_url` or `repo_url`, keep the entry
   with `final_on = today` and `recheck_on = today + S`; otherwise
   delete it.
2. If any justification or status changed, save with PaperTrail enabled
   (this is a real content change and should be in the history),
   recording the author as user ID 0:
   `PaperTrail.request(whodunnit: SYSTEM_USER_ID) { ... }`, with a new
   constant `SYSTEM_USER_ID = 0` and a comment saying it marks automated
   edits and that no user has that ID (PostgreSQL IDs start at 1). This
   keeps the existing `versions.whodunnit` format (a numeric user ID
   stored as a string, or `nil` with no web user), so queries that cast
   or join it still work, while distinguishing these edits from other
   background changes, which leave it `nil`. Save with `touch: false` so
   `updated_at` doesn't change: inactivity reminders use it
   (`projects_to_remind`), and an automated edit shouldn't make an
   abandoned project look active. PaperTrail still records the version.
   Save with `validate: false` too. This isn't about whether the link is
   broken; that's already decided. Rails validates every field, so if we
   tightened a rule after the project was last saved, an unrelated old
   value would block this save, and we'd retry it every day.
   Record badge-level changes with `record_pending_losses` and
   `notify_if_levels_changed`, as #3170 does today.
3. If only a base URL was involved, write just the bookkeeping columns;
   nothing else changes and there's no badge-level effect.
4. Purge the project's CDN data.

If the badge level drops, the existing badge-loss email, gated by the
same preferences, tells the owner. There's no separate "now failed"
broken-link email.

Because we reload under a row lock, our save can't hit a stale
`lock_version`. The save does increment `lock_version`, so an owner who
had the edit form open will get the app's existing "changed since you
started" conflict handling (`ProjectsController`, rescue of
`ActiveRecord::StaleObjectError`) on their next save. That's rare and
correct: their form doesn't include our change.

### The broken-link marker

The marker is the existing format from `LinkChecker.format_broken_prefix`:

```text
// 🔗💥 Broken link (FAILED): <https://example.org/x>, detected 2026-12-01. ...
```

**Its position matters.** At the start of the justification, it means the
justification no longer counts, so a Met or N/A answer there doesn't count
toward a badge. At the end, it only tells readers (human or AI) that the
link broke. We put it at the end while the justification cites another
link that we haven't marked broken, because a broken link is often only an
extra example. In a check of 50 projects with badges on 2026-12-29, some
answers cited both broken and working links. This can be wrong, e.g., if
the text says "because of X and Y", but we'd rather err that way. If the
last link breaks too, its marker goes at the start.

We don't normally limit this to criteria that require a URL, because
readers need the evidence either way.
`BADGEAPP_BROKEN_LINK_ONLY_IF_URL_REQUIRED` turns on that limit in case we
need it.

The `🔗💥` emoji (`LinkChecker::BROKEN_LINK_EMOJI`, LINK plus
COLLISION) is the language-neutral cue, so readers who don't read
English still see that a link broke; the date and URL are also
language-neutral. The English words are there for screen readers and
English readers. We keep the words in English instead of the owner's
locale because the marker is stored in the justification and matched by
`BROKEN_LINK_PREFIX_REGEX` and by `BROKEN_LINK_FAIL_RE` in
`project-form.js`; one fixed format keeps that matching simple and
reliable. Keep this format unchanged.

### Markers stop repeats

Replace `LinkChecker.extract_urls_including_flagged` with
`extract_urls_outside_markers`: a URL that appears only inside a
broken-link marker in a justification isn't in use for that criterion. If
the owner puts the URL back into normal text (e.g., sets Met again with
the same link), it starts fresh at None and must go through the whole
cycle again.

The client-side check in `app/assets/javascripts/project-form.js`
(`BROKEN_LINK_FAIL_RE`) and the length allowance in
`CriterionFieldValidator.justification_within_max_length?` stay, but only
for the broken-link marker.

## The batch

`Project.check_projects_links`, run by the `daily` task:

1. **Canary.** Check two known-good external URLs on unrelated
   infrastructure: <https://github.com/ossf/best-practices-badge> (this
   app's own repository; most project links are on GitHub) and
   <https://www.google.com/>. Both must be OK. If either isn't (FAIL or
   INCONCLUSIVE), abort the run without changing anything and say so in
   the log summary: our results for that run would likely be corrupted
   by problems unrelated to the projects' links. A skipped day costs
   little, since every state change needs failures on several days
   anyway. If the summaries show canaries failing often, investigate.
2. **Due re-checks.** Select projects with `recheck_due_on <= today`,
   oldest first, up to `BADGEAPP_MAX_LINK_RECHECKS`. For each, check the
   entries whose `recheck_on <= today` and that are still in use. Re-checks
   have their own cap instead of sharing the rotation's: each fetches
   only a few URLs, and at a low rotation limit (e.g., 3) a few failing
   projects would otherwise take every slot and stop the rotation.
3. **Normal rotation**, up to `BADGEAPP_MAX_LINK_CHECKS` projects, least
   recently checked first (`LINK_CHECK_ORDER`). Ties, e.g., projects we've
   never checked, go by the higher of the metal and baseline levels (gold
   and baseline-3 first), then least recently edited. For each, check
   every URL in use and set `last_link_check_at`. A project selected in
   step 2 isn't selected again here.
4. **Safeguard.** Collect the results for the whole run before applying
   any of them. Among the rotation's URLs that had no entry before the
   run, if at least `M` were checked and more than `X`% of them were
   FAIL, discard everything, change nothing, and report it in the log
   summary. This protects against our own network or DNS breaking
   mid-run. We count only URLs without entries because those with
   entries recently failed, so including them could abort a healthy run.
   The memory cost is bounded by the two caps.
5. **Apply** the transitions per project, each in its own locked
   transaction on freshly reloaded data (the owner may have edited the
   project during the run), then send the log summary.

`BADGEAPP_MAX_LINK_CHECKS` limits only the rotation. That's what lets us
start slowly. It's 0 (off) by default; see "Rollout".

**Stop a host after a 429.** Once any request to a host returns 429 in
a run, every remaining URL on that host in that run counts as
INCONCLUSIVE without a request. The host has told us to slow down, and
continuing would only make it worse (and make tomorrow's run worse too).
The canary is exempt, since it runs first. GitHub, where most project
links live, is the likeliest case; phase 2 (below) moves most GitHub
checks to the API, which has a much higher allowance.

## The check after a save

When the owner saves, they're right there, which is the best time to
tell them about a problem. But they're also waiting, and checking every
URL in the project made every save slow. So what we check depends on what
they did (`link_fields_to_check`), whatever the criteria's status:

* "Save (and continue)" checks only the base URLs and justifications that
  the save changed, and justifications whose status it changed.
* "Submit (and exit)" checks those first, then the base URLs and the rest of
  that form.
* "Submit (and exit)" when nothing changed checks the whole project, so
  owners have a way to check everything. The button's tooltip says so.
* The permissions form has no links, so saving it doesn't check any.

It works this way:

* Check the URLs in that order until the existing 10-second budget
  (`LINK_CHECK_SAVE_MAX_DURATION`) runs out. URLs not
  reached are simply not reported. It keeps the 3-second per-request timeout
  with no retries. A shared cache remembers working URLs for 2 hours, which
  makes repeated saves cheap. It doesn't remember failures, so if an owner
  fixes a page and saves again, we notice.
* If we can't connect to a site (or it answers 429, "too many requests"), we
  give its other links the same result without trying them, for 5 minutes.
  Projects often have many links to one dead site (e.g., an old website),
  which could use up the budget. We spend at most 2 seconds connecting. A
  page that's missing, slow, or gives a server error doesn't mean that its
  site is dead. The batch doesn't do this, because it needs evidence about
  each link.
* OK deletes the URL's entry, including a Final base-URL entry, so the
  indicator disappears as soon as the owner fixes the site or the field.
* A timeout is shown separately, as "took too long to answer", because one
  3-second try can't tell a slow site from a dead one.
* FAIL is shown to the owner but never creates, advances, confirms, or
  finalizes an entry, because one 3-second attempt is weak evidence.
* It never writes markers or queues email.
* The page after the save lists every link that failed at the top, as a field
  and the link's number in it (e.g., "contribution #1, #4"), changed fields
  first. We number a field's links from 1, and a repeated link only once.
  The text has no counts or ordinals, so that it's easy to translate. If
  there are only a few, it also shows their URLs.
* That page also highlights each such field, lists its links' numbers there,
  and opens its panel.
* "Save (and continue)" shows the form again in the same response, so it
  already knows the problems. "Submit (and exit)" redirects, so we put them
  in the URL, e.g.,
  `?links_failed=contribution_justification:1,4~homepage_url:1&links_slow=test_justification:2`.
  In each, `~` separates fields, `:` ends a field's name, and `,` separates
  numbers. A list that's too long ends with `~more`.
* We don't use the in-memory cache for this, because another dyno might
  answer the next request. The flash is stored in the session cookie, which
  can't exceed 4 KB, so it has the whole warning only if that's short
  (`LINK_WARNING_MAX_BYTES`); otherwise, the page shows the URL's list. We ignore the URL's list unless there's
  a flash message from the save, so reloading or sharing it doesn't show old
  results. It contains no links, so nobody can use it to add a link or text
  to our page.

The cost is up to 10 seconds added to a "Submit (and exit)" on a
form with many URLs. The pre-check makes that less likely.

### The pre-check

When we show an edit form, a background thread (`LinkPrechecker`) checks
the links already saved in it. The check after a save then finds the working
ones in the shared cache. That mainly helps "Submit (and exit)". It can't help
with links typed since then, and it helps little with broken ones, because
we don't remember failures. It allows a slow site 10 seconds, not 3, so it
also prevents some "took too long to answer" warnings.

Its purpose is to save time, so it must not slow down the site:

* There's one thread per web process. It does one thing at a time, and pauses
  between them. If 10 forms are waiting, we skip new ones.
* The request only hands over text that it already loaded. The thread renders
  the text to find its links, since rendering is most of the CPU time.
* It doesn't use the database.
* It checks a form at most once every 2 hours, for at most 60 seconds.
* It never changes a project or tells anyone anything. It only fills the
  cache, which only the check after a save uses.

It uses only saved values, never those proposed in the edit form's
query string. Otherwise, an attacker could get someone to follow a link that
makes us fetch the attacker's URLs.

The cache is in the web process's memory. With several web processes, a
save may go to one that didn't do the pre-check, and then it's just slower.
Each process also has its own limits, so the total work could be larger.

## Phase 2: GitHub links through the API

Most project links are on github.com, and GitHub rate-limits heavy
unauthenticated page fetches. We can't use a logged-in user's token for
periodic checks, but the app already has its own GitHub credentials:
`config/initializers/octokit.rb` configures Octokit globally with the
app's OAuth credentials (`GITHUB_KEY` and `GITHUB_SECRET`), and code
such as `GithubBasicDetective` already uses `Octokit::Client.new`
without a user token. Requests made that way count against the app's
API allowance, which I believe is about 5,000 per hour (verify in
GitHub's current documentation). No new secrets are needed.

This is a second phase: at the starting rate of 3 projects per day,
page fetches are fine. Do it before raising the limit much.

1. **Check github.com links through the REST API.** After
   normalization, translate `https://github.com/OWNER/REPO` to
   `GET /repos/OWNER/REPO`, and `.../blob/REF/PATH` or
   `.../tree/REF/PATH` to `GET /repos/OWNER/REPO/contents/PATH?ref=REF`.
   Anything else (issues, wiki, releases, and so on) falls back to an
   ordinary page fetch. API 200 is OK; 404 is FAIL (deleted, renamed without a redirect, or
   private); a rate-limit 403 or 429 is INCONCLUSIVE; other responses
   follow the normal classification. Follow API redirects (a renamed
   repository returns one).
2. **Use GitHub's rate-limit headers.** Each API response reports the
   requests remaining (`X-RateLimit-Remaining`). When it drops to
   `BADGEAPP_GITHUB_API_RESERVE` (default 1,000), stop GitHub API checks
   for the rest of the run, and treat the remaining GitHub URLs as
   INCONCLUSIVE without a request. The reserve keeps the link checker from
   using up the allowance that the automatic checks need for visitors
   who aren't logged in.
3. **Group by repository.** Within a run, check each repository once
   (`GET /repos/OWNER/REPO`) before its paths. If it's 404, every URL
   under it is FAIL without further requests. If it exists, check only
   the specific paths. Many projects cite a dozen files in their own
   repository, so this saves many requests.

We stay within GitHub's limits: no rotating IP addresses, disguised user
agents, or similar evasion. The app identifies itself honestly.

## Log summary

`ReportMailer.report_broken_links_summary` (to `REPORT_LOG_EMAIL`, sent
only if it's set) lists, per run:

* URLs newly Confirmed, by project;
* URLs that became Final, by project, noting base URLs and any
  badge-level change;
* whether the canary or the safeguard aborted the run;
* the re-check backlog: how many re-checks are overdue, and how many
  days the oldest has waited;
* hosts we stopped after a 429, with how many URLs were skipped;
* counts of OK, FAIL, and INCONCLUSIVE results, and the hosts with the
  most INCONCLUSIVE results (so a human can notice a host that always
  refuses us).

Suspect entries aren't listed; there are too many and they mostly clear
themselves. The backlog and canary numbers are there so a growing
backlog or a stalled canary gets noticed before it matters (a stalled
canary shows as an ABORTED summary every day).

## Settings

Each is read once at startup into a constant, like the existing ones,
and documented in `docs/implementation.md`:

| Variable | Default | Meaning |
| -------- | ------- | ------- |
| `BADGEAPP_MAX_LINK_CHECKS` | 0 | existing: projects per run in the rotation (0 turns it off) |
| `BADGEAPP_MAX_LINK_RECHECKS` | 20 | projects per run for due re-checks |
| `BADGEAPP_LINK_RECHECK_DAYS` | 3 | R: days between re-checks of a failing URL |
| `BADGEAPP_LINK_CONFIRM_FAILURES` | 3 | K: failures, on different days, needed to confirm |
| `BADGEAPP_LINK_CONFIRM_DAYS` | 6 | D: minimum days from first failure to confirmation |
| `BADGEAPP_BROKEN_LINK_GRACE_DAYS` | 14 | existing: G, days from confirmation to Final |
| `BADGEAPP_BROKEN_LINK_ONLY_IF_URL_REQUIRED` | false | if `true`, broken links change an answer only if its criterion requires a URL |
| `BADGEAPP_LINK_PRECHECK` | true | if `false`, turn off the pre-check |
| `BADGEAPP_LINK_STALE_DAYS` | 30 | S: drop a Suspect or Confirmed entry with no counted failure for this many days; also the re-check interval for Final base URLs |
| `BADGEAPP_LINK_ABORT_MIN_URLS` | 20 | M: safeguard applies only with at least this many URLs |
| `BADGEAPP_LINK_ABORT_PERCENT` | 50 | X: abort if more than this percent FAIL |
| `BADGEAPP_MAX_BROKEN_LINK_NOTIFICATIONS` | 10 | existing: warning emails per run |
| `BADGEAPP_GITHUB_API_RESERVE` | 1000 | phase 2: stop GitHub API link checks for the run when this many requests remain |

With the defaults, re-checks every 3 days put the three failures on
days 0, 3, and 6, so the earliest warning is 6 days after the first
failure (D = 6 matches R × (K − 1); a larger D would just add a wait for
the next re-check). Nothing visible changes until at least 20 days after
the first failure. A Final base URL that starts working again is noticed
within 30 days by its re-check, or immediately when the owner saves.

## Code to remove or replace

From `app/lib/link_checker.rb`:

* `BROKEN_LINK_GRACE_REGEX`, `format_grace_warning`,
  `grace_detected_date`, `grace_warning_url`;
* `extract_urls_including_flagged` (replaced, see "Markers stop
  repeats");
* `strip_broken_link_markers` shrinks to handle only the broken-link
  marker.

From `app/models/project.rb`:

* `check_base_links_with_grace`, the separate `homepage_url` unit, and
  the `homepage_url` and `repo_url` cases in `urls_for_criterion`;
* `handle_single_link_check`, `recover_link_if_flagged`,
  `grace_period_expired?`, and the "future-dated marker restarts the
  grace period" rule (owners can no longer edit the state);
* `check_and_handle_broken_links!`, `persist_broken_link_changes!`,
  `queue_broken_link_notifications`,
  `queue_new_broken_link_notification`, and `broken_links` (only tests
  call it);
* in the sending code, `current_broken_link_notification`'s marker
  parsing (it reads `pending_findings` instead), and
  `BROKEN_LINK_NOTIFICATION_PROJECT_FIELDS` and
  `BROKEN_LINK_NOTIFICATION_KIND` switch to the new columns and flag.

From `app/controllers/projects_controller.rb`:
`notify_owner_of_new_broken_links` and `new_broken_link_marker`.

Keep and adapt: `urls_for_link_check` and `link_check_units_for` (the
check after a save uses them to put changed fields first),
`check_links_after_save!` (rewritten as above), the rotation query and
its index, `reload_broken_link_notification_fields` (generalized to the
row lock under "Data"), `write_bookkeeping_columns`, the sending loop's
cap and retry handling, `format_broken_prefix`, the mailers and their
gating, and the `daily` task ordering (link check last).

New, small, pure functions in a plain module, `LinkFailureState` in
`app/lib/`, which keeps the state rules out of the already large
`Project` model and makes them easy to test without the database:

* `transition(entry, result, today, base_url:, settings:)` returns
  `[new_entry_or_nil, event]`, where `event` is `:none`, `:confirmed`,
  or `:final`;
* `expired?(entry, today, settings)` for the stale rule;
* `recheck_due(entries)` returns the earliest `recheck_on`, or `nil`;
* `parse(json)` returns validated entries, dropping malformed ones and
  enforcing the cap.

## Emails and text

* Rewrite `report_mailer.broken_links_body_*` and the owner email
  templates: list each URL with its first failure date and the date on
  or after which we'll mark it failed if it's still broken; say we
  haven't changed anything yet; say that if the link works again, or they
  replace it, nothing more happens. Say what happens otherwise: for a
  justification URL, the criterion changes from Met to `?`; for
  `homepage_url` or `repo_url`, we show a broken-link note next to the
  field (we never change it ourselves).
* New locale keys for the base-URL indicator and the flash after a save.
* English only at first; other locales fall back until translation.io
  catches up.

## Tests

Unit tests for `LinkFailureState` (no database):

* every cell of the transition table, for both justification and base
  URLs;
* a second failure on the same day as `last_failed_on` doesn't increment
  `failures` or change any date; one on a later day does;
* confirmation requires both K failures and D days (each alone isn't
  enough);
* Final only on FAIL on or after `confirmed_on + G`; INCONCLUSIVE at the
  deadline doesn't finalize;
* `recheck_on` follows the table, including `min(today + R,
  confirmed_on + G)` during the grace period, and `today + R` (not
  tomorrow) after INCONCLUSIVE in every state;
* expiry after S days without a counted failure, from Suspect and
  Confirmed; never for a Final base URL;
* `recheck_due` with zero, one, and several entries;
* `parse` drops malformed entries and enforces the cap.

`LinkChecker`:

* each response class maps to the right result (404, 410, and, after
  retries, timeouts as FAIL; bot challenges sent with 2xx, other 4xx,
  and, after retries, 5xx as INCONCLUSIVE);
* local URLs return `:inconclusive`, and SSRF-blocked URLs and redirects
  to local or private ones return `:fail`, without a request to them;
* a 404 or 410 is `:ok` if the browser-like retry gets the page, and
  otherwise `:fail`;
* `normalize_url` converts non-ASCII host names and paths, and a URL
  that's still unparsable returns `:inconclusive`;
* `normalize_url` removes fragments: `https://x/doc#FOO` and
  `https://x/doc#BAR` cause one fetch and share one `pending_findings`
  entry, and a broken-link marker for one covers the other;
* `extract_urls_outside_markers` ignores URLs inside broken-link
  markers but finds the same URL elsewhere in the text.

`Project` and the batch:

* **one failure is silent:** no marker, no status change, no email, no
  indicator; `pending_findings` has a Suspect entry;
* failures over time confirm and set the pending flag, still with
  nothing visible;
* a success at each stage clears the entry and sends nothing;
* Final for a justification URL writes the marker into every
  justification containing it, changes Met to `?`, leaves N/A and Unmet
  alone, records a PaperTrail version with `whodunnit` `"0"`, doesn't
  change `updated_at`, and purges the CDN;
* **no repeats:** after Final, further checks with the link still broken
  change nothing and send nothing;
* putting the URL back into normal text starts a new cycle from None;
* **a dead `homepage_url` or `repo_url`:** checked even when no criterion
  is Met (e.g., a baseline-only project); Final sets `final_on`, changes
  no text or status, and purges the CDN; later failing checks send
  nothing and start no new cycle; the entry doesn't expire and is
  re-checked every S days; an OK (batch or save) deletes it; changing
  the field drops it, and the new URL starts fresh; nothing is ever
  written to `homepage_url_justification` or `homepage_url_status`;
* a URL that's both the homepage and cited in a Met justification: Final
  marks the justification, changes Met to `?`, and keeps the entry with
  `final_on`;
* the indicator appears next to `homepage_url` or `repo_url`, in view
  and edit modes on every form (passing, silver, gold, and baseline),
  only when that field's current URL has a `final_on` entry;
* the batch ignores URLs that appear only in Unmet or `?` criteria, and
  drops their entries;
* removing a URL drops its entry;
* due re-checks respect `BADGEAPP_MAX_LINK_RECHECKS`, don't use the
  rotation's limit, and a project isn't checked twice in one run;
* the batch never reads the shared save-time cache;
* the run aborts with no state changes if either canary is FAIL or
  INCONCLUSIVE, and runs normally only when both are OK;
* after a host returns 429, the rest of that host's URLs in the run are
  INCONCLUSIVE with no further requests to it; other hosts are
  unaffected;
* the log summary reports the overdue re-check count, the oldest wait,
  consecutive canary aborts, and hosts stopped after a 429;
* the safeguard counts only rotation URLs without prior entries: many
  failing re-checks don't abort a healthy run, but widespread new
  failures do, with no state changes;
* concurrent writers: a save that clears an entry while the batch is
  applying results isn't undone (row lock, reload at apply time);
* an owner's save after a concurrent Final gets the normal edit-conflict
  message.

Notifications:

* **confirmed sends exactly one email**, listing all newly Confirmed URLs
  for the project, and a second run sends nothing;
* **opted-out owners get no email** (`important_notifications` false),
  and neither do owners without a deliverable address; both still get
  `notified_on` set and the flag cleared;
* a URL that recovers before sending is dropped from the email; if all
  recover, nothing is sent;
* a failure at send time doesn't change `failures` or any date;
* a transient delivery failure retries, using the existing attempts
  logic.

Controller:

* a save with a failing URL shows the flash, writes no marker, queues no
  email, and doesn't create or change any entry;
* a save with a working URL clears its entry, including a Final base-URL
  entry;
* a save checks changed fields first, then other fields (including
  Unmet and `?` criteria and base URLs) within the time budget.

GitHub (phase 2):

* each supported URL form maps to the right API request, and other
  forms fall back to a page fetch;
* API 200, 404, and rate-limit responses map to OK, FAIL, and
  INCONCLUSIVE; a renamed repository's redirect is followed;
* at the reserve, the run stops GitHub API checks and treats the rest
  as INCONCLUSIVE without requests;
* a 404 repository makes all its URLs FAIL with one request; an existing
  one is checked once, then its paths.

Mailers: the existing `log_reports` helper in
`test/mailers/report_mailer_test.rb` already covers the summary's
destination; add content tests for the new summary fields.

## Rollout

1. Implement on `pr3101-link-checks` (redoing the edited migration
   locally), run `rake default`, and push.
2. Merge with the rotation off (`BADGEAPP_MAX_LINK_CHECKS` unset or 0), so
   at first we only warn people when they save. On 2026-12-29 we checked
   the 50 projects the rotation would check first (all gold). Of their
   1,438 links, 202 failed (14 of those on one site having an outage), and
   32 of the 50 projects would have lost at least one badge level. Those
   were among the least recently edited projects, so we expected a lower
   rate overall, but that was too many to leave to their owners. So before
   turning on the rotation, fix many broken links using
   `script/fix_broken_links` (see [its documentation](fix-broken-links.md)).
3. Set `BADGEAPP_REPORT_LOG_EMAIL` once the
   `best-practices-badge-staging-log` and `best-practices-badge-log`
   lists exist, and watch the summaries.
4. Before raising the limit much, implement phase 2 (GitHub links
   through the API).
5. Once far fewer projects would lose a level, turn on the rotation and
   raise its limit in steps (e.g., 1, 3, 10, then 30) as the
   summaries show sensible results.

## Open questions

* Do the defaults (R = 3, K = 3, D = 6, G = 14, S = 30) feel right, or
  should the first warning wait longer?
* Should the owner's edit form also show Confirmed justification URLs
  before they become Final? The plan says no for now; the email is
  enough.

## Implementation notes

Where phase 1's code differs from the original plan, and why:

* `pending_findings` is `text` holding JSON, and `recheck_due_on` is
  a date, to limit PostgreSQL-specific constructs; dates are all we need.
  Both have general names, and link state is nested under `"links"`, so
  other checks can reuse them (see "Data").
* The pending flag is an integer (0 or 1) with a `sent_at` column, so
  the broken-link warning is just another entry in
  `Project::NOTIFICATION_SERIES` and reuses its sending loop unchanged.
  So an opted-out owner's warning stays pending instead of being marked
  notified (see "Sending the warning").
* The summary doesn't count consecutive canary aborts; that would need
  state kept between runs.
* A marker covers its URL anywhere in that justification, after
  normalization, because Final keeps the owner's text (including the
  URL) after the marker. A justification can have several markers.
* A tiny race remains: a URL confirmed while its warning is being sent
  may have its flag cleared by that send. Its entry still has no
  `notified_on`, and it still becomes Final on schedule; only the
  warning is lost.
