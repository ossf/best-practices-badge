# Who can edit a badge entry because of GitHub

<!-- SPDX-License-Identifier: (MIT OR CC-BY-3.0+) -->

A badge entry owner, our admins, and the editors listed for that entry
can always edit it. This document explains who *else* can edit it
because of their rights on GitHub, and why we check what we check.
We go into some detail here because GitHub lets people rename their
accounts, and then lets someone else take the old name.

## Three different things

These are easy to confuse, so we use a separate name for each:

* **Badge entry owner:** the user on *our* site who controls the badge
  entry (`projects.user_id`). Only the badge entry owner or an admin can
  give the entry to someone else. Nothing in this document changes that.
* **Repository's GitHub account:** the user or organization on *GitHub*
  that the repository belongs to, e.g., `alice` in
  `github.com/alice/foo`. We record its numeric ID in
  `projects.repo_github_account_id`.
* **GitHub repository ID:** GitHub's numeric ID for the repository
  itself, e.g., for `foo`. We *don't* use this to decide who can edit. If
  `alice` replaces `foo` with a new repository at the same URL, that's
  legitimate, but the repository ID would be different. We only use it to
  confirm that a repository moved, and we don't store it.

The first two are often the same person, but needn't be. For example, the
repository's GitHub account may be an organization, and the badge entry
owner may be one of its members.

## The rule

If you logged in using GitHub, you can edit a badge entry if both of
these are true:

1. **You can push to it:** the entry's `repo_url` is a GitHub repository,
   and GitHub says you can push to it.
2. **It's still in the same GitHub account:** the repository's GitHub
   account is the same one as when we recorded it, *or* it's the badge
   entry owner's own GitHub account.

It doesn't have to be *your* GitHub account. Normally this just works: if
you can push to the repository, you can edit its badge entry. The second
part only matters if the URL now leads to someone else's repository.

## Why the URL isn't enough

GitHub lets people reuse older names. If you rename or delete your GitHub
account, someone else can take your old name. For example:

1. Alice's GitHub account has the repository `github.com/alice/foo`,
   which has a badge entry.
2. Alice renames or deletes her GitHub account, so `alice` is available.
3. Mallory registers `alice` and creates a repository named `foo`.
4. Alice's badge entry still has the same URL, but it's now Mallory's
   repository, and GitHub correctly says that Mallory can push to it.

If we trusted the URL alone, Mallory could edit Alice's badge entry,
and could also add an editor who'd keep access after we noticed.
Alice wouldn't have to do anything wrong, or even be told.

Comparing the *username* of whoever logged in to the name in the URL has
the same problem, and doesn't even need the repository, so we don't.

## How we check it

GitHub gives every user and organization account a numeric ID. It stays
the same when the account is renamed, and it's never given to another
account. It isn't secret. GitHub
[recommends using IDs for this](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/best-practices-for-creating-an-oauth-app),
and [warns that old usernames can be claimed by others](https://docs.github.com/en/account-and-profile/concepts/username-changes).

* When `repo_url` is set or changed, we ask GitHub which account the
  repository belongs to, and record that account's ID.
* When we need to know if you can edit, we ask GitHub about the
  repository using *your* GitHub token. The answer includes both your
  permissions *and* the current ID of the repository's GitHub account,
  so this takes one request.
* You get edit rights this way only if you can push *and* that current ID
  of the repository's GitHub account (as reported by GitHub)
  matches the ID we recorded. If GitHub doesn't answer, or (normally) if
  we have no recorded ID, you don't. In short, you lose any edit rights you got
  this way if the URL is the same but the repository now belongs to a
  different GitHub account (which means something unusual has happened).
* There's one exception. If the badge entry owner logged in to our site
  using GitHub, and the repository's GitHub account is now the owner's
  own account, we accept it whatever ID we recorded (if any). Nobody else
  can have that account's ID, so this is safe. For example, if the
  recorded ID is 0 (below) because Alice's repository was briefly gone,
  people who can push to it can edit again once it's back in her account.

Continuing the example, suppose we recorded the ID of Alice's GitHub
account as 111:

* **Alice replaces `foo` with a new repository at the same URL.** The
  repository's GitHub account is still 111, so people who can push to it
  can edit.
* **Alice renames her account to `alice2`.** GitHub redirects the old URL
  to `alice2/foo`. The account is still 111, so nothing changes.
* **Mallory then takes the name `alice` and creates `foo`.** The old URL
  now leads to Mallory's repository. Its account is 222, not 111, so
  Mallory is refused.
* **Alice moves `foo` to an organization.** The repository's GitHub
  account is now the organization, 333, and its URL has changed. Once
  someone updates `repo_url`, we record 333. They can do that right away
  (see below). Until then, only the badge entry owner, the listed
  editors, and admins can edit the entry.

## When the recorded ID changes

The recorded ID helps decide who can edit, so it changes only when:

* `repo_url` changes to a different repository URL. Cosmetic changes
  (`http` to `https`, or a trailing slash) don't count.
* An admin with access to our servers runs a command to fix one entry, as
  described below.

In particular, saving an entry without changing its `repo_url` never
updates the ID. If it did, and Mallory had taken over Alice's old name,
Alice's next routine edit would give Mallory access.

`repo_url` helps decide who can edit, so
[automation proposals](automation-proposals.md) can't change it.

## If there's no recorded ID

When `repo_url` changes, we clear the old ID before asking GitHub for the
new one. If GitHub doesn't answer (e.g., it's down), the ID stays empty,
and nobody gets edit rights this way until it's filled in (except as
described under "Enforcing and non-enforcing modes").

If GitHub *does* answer, but says there's no such public repository
(e.g., it was deleted or made private), we record 0. GitHub's IDs start
at 1, so 0 never matches, and nobody gets edit rights this way (except
by the badge entry owner's own account, above). Unlike an empty ID, we
don't keep asking GitHub about it. That's deliberate: if the repository
reappears, we can't tell if it's Alice's again or Mallory's, so we don't
quietly record its account. The badge entry owner can still edit, and
can add editors; an admin can recheck the entry (below).

The migration that adds the column queues a background job
(`FillGithubAccountIdsJob`) that fills in the empty IDs, so you don't have
to do anything. It waits 15 minutes first, so that the previous release's
workers (which don't have this job) are gone. It asks GitHub about each
entry whose ID is empty, and records what it says, including 0 for "not
found". It never replaces an ID we already have, and skips entries whose
ID is 0. It handles one entry at a time, pausing 5 seconds between them,
to be gentle on GitHub. That's 720 requests an hour, so
even if staging and production run it at once (they may share the app's
GitHub key), they use under a third of GitHub's limit of 5,000 an hour,
leaving plenty for normal use. So it takes about a day. It saves each
answer as it gets it, without changing the entry's modification time or
lock version (so nobody's open edit form fails), so stopping partway
loses nothing it has saved. It doesn't print or log each entry.

It's one job, but it survives dyno restarts. It's an Active Job
*continuable* job: after each entry, if the worker is stopping, it stops
and requeues itself. It doesn't record where it was; the database already
shows which entries still need an ID, so it just continues with those.
Only the entries GitHub didn't answer for get asked again. Stopping can
take a few seconds, so in production we give solid_queue's workers 15
seconds to stop (`shutdown_timeout`), not the default 5.
A killed worker (e.g., one using too much memory) can't requeue the job,
so solid_queue marks it failed. That happens often, so `rake daily`
retries it if it failed.

You can also run `rake fill_github_account_ids`, which does the same in
one go and prints what it does. Use it to retry entries that GitHub
didn't answer for.

This records whichever GitHub account has the repository *now*. We can't
detect a name that changed hands before then. So after the first fill,
don't run it for all entries again without a good reason: if Alice
deleted her account, and Mallory has since created `alice/foo`, we'd
record Mallory's account.

To fix one entry, e.g., project 1234, run
`rake 'fill_github_account_ids[1234]'`. This asks GitHub about that entry
*even if* it already has an ID, and prints the old and new values. If
GitHub doesn't answer, the ID doesn't change.

If GitHub says there's no such repository, a real recorded ID doesn't
change either; we record 0 only when there's no ID yet. This special
case is deliberate. A real ID is better than 0: if the repository comes
back in the same account (e.g., Alice made it private for a while), it
still matches, and if Mallory recreates it, it still doesn't. Replacing
it with 0 would only lock out Alice's collaborators, and gain nothing. First make sure that the
repository really belongs to that project.

## Enforcing and non-enforcing modes

It takes hours to fill in IDs for all the existing entries. If we
enforced the rule fully from the start, people who can edit only because
of GitHub would be locked out until we got to their entries. So there are
two modes, which differ *only* when there's no recorded ID:

| Recorded ID | Enforcing (the default) | Non-enforcing |
| --- | --- | --- |
| Matches | Allowed if you can push | Allowed if you can push |
| Different | Refused | Refused |
| Empty | **Refused** | **Allowed if you can push** |
| 0 (no such repo) | Refused | Refused |

So even in non-enforcing mode, an entry is protected as soon as its ID is
recorded. An entry whose ID is still empty isn't protected from someone
who takes over the name, so use non-enforcing mode only during the first
fill.

Enforcing is the default, so a missing or mistyped setting is safe. We're
in non-enforcing mode only if the environment variable
`BADGEAPP_ALLOW_EMPTY_GITHUB_ACCOUNT_ID` is exactly `true`. To switch:

1. *Before* deploying the migration, set the variable to `true`.
2. Deploy. The migration adds the column and queues the fill.
3. Check on the fill now and then with
   `heroku run rake github_account_ids_status -a APP`. It prints how many
   GitHub repo URLs have no recorded ID, and the latest fill job's status.
   If that job failed, `rake daily` retries it.
4. When the fill is done (the count stops dropping, leaving only entries
   GitHub didn't answer for), remove the variable. The app restarts and starts
   enforcing; there's no need to deploy again.

After that, there should be no reason to set it again, so we can remove
the variable and non-enforcing mode from the code.

## Updating `repo_url` after a move

We normally limit how often `repo_url` can change, so that a project
can't keep switching it to claim other projects' good reputations. But we
want real moves to be easy. If GitHub reports the same repository ID for
the old and new URLs, the repository was renamed or moved, so anyone who
can edit the entry can update `repo_url` immediately.

This doesn't help Mallory. Mallory can't edit the entry, and once
Mallory's `foo` replaces the old URL's redirect, the two URLs have
different repository IDs. If Alice hasn't updated `repo_url` by then, the
usual limit applies to her, but an admin can change it at any time.

## If you delete and recreate your GitHub account

Your new GitHub account has a new ID, so you're a new user on our site,
without your old badge entries. An admin can transfer them to you, and
can fix the recorded IDs as described above. The admin must first check
that you're the same person: having the old username proves nothing,
since that's what Mallory has in the example above.

## Limits

* We trust GitHub's answers about identity and permissions.
* An entry's listed editors keep their rights until someone removes
  them, whatever happens on GitHub.

## Possible future extensions

We left these out to keep the code small and easy to review. We could add
them if we find we need them:

* **Retry empty IDs automatically.** `rake daily` could retry the entries
  that GitHub didn't answer for (empty, not 0), e.g., by queuing the fill
  job.
* **Reconnect recreated GitHub accounts at login.** We've seen this only
  once for a user with badge entries. This is risky, because it lets a
  login take over an existing user, so we'd require *all* of these: we
  don't know the new GitHub ID; exactly one of our GitHub users has that
  username, and isn't an admin; that user's email address is one GitHub
  says the new account has verified; and GitHub says the old ID no longer
  exists. The last one matters if Alice only renamed her account, and
  Mallory got both her old name and her lapsed email domain. We'd then
  replace the old ID everywhere, and end the user's other sessions. If
  Alice *deleted* her account, and Mallory got both her name and email
  address, we'd still be fooled.
* **Show the IDs.** The permissions page could show the recorded ID, and
  the user page could show the user's GitHub username and ID. That would
  make it easier to see why someone can't edit. These IDs aren't secret.
