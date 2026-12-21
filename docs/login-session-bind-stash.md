# Binding a pending resubmission to the user who was logged out

This extends the pending-resubmission ("stash") design in
[login-session-18.md](login-session-18.md) (Steps 18, 21, and 22) and
[login-session-simplify.md](login-session-simplify.md) Part 2.

## The problem

If you're quietly logged out while editing (e.g., your session idles
out), we stash what you tried to save, and fill it back into the form
after you log in. The stash's token travels in the login page's URL.

Nothing tied a stash to a person. So anyone, even without an account,
could send a `PATCH` with chosen values, get a login URL with a token,
and send that URL to a project's owner. If the owner logged in through
it, their edit form contained the attacker's values, unhighlighted, with
"We filled in what you typed below". Nothing was saved unless the owner
clicked Save, but we told them that the values were their own.

This could plant `repo_url`, `homepage_url`, and some user settings
(never `email` or `password`, which are never stashed). `repo_url`
matters most: we let people who control a project's GitHub repository
edit its badge entry.

Step 21 accepted this risk because a separate page then required an
explicit "Resume" click. Part 2 later removed that page.

## The design

1. When `setup_authentication_state` finds that a request's session has
   expired, it records whose it was in `@expired_session_user_id`. The
   request passed the CSRF check and has that user's secret session id,
   so an attacker can't produce one for someone else.
2. `stash_pending_resubmission` stashes nothing unless that's set, and
   stores it in `pending_resubmissions.user_id`.
3. `PendingResubmission.find_by_token` requires a `user_id:` and only
   finds that user's stashes, so a token is useless to anyone else.
4. `LoginSession.purge_stale` keeps expired rows for
   `LoginSession::PURGE_GRACE`. Otherwise the daily purge would usually
   delete the row before the user came back, losing their edit. Expired
   rows still can't log anyone in. A longer period would recover more
   edits, but would also keep IP addresses and user agents longer.

[Automation proposals](automation-proposals.md) don't use stashes: their
values stay in the URL, are highlighted, and can't set `repo_url` or
`homepage_url`.

## Limits

* If a session was *revoked* (e.g., by a password change), its row is
  gone, so nothing is stashed. That's intended: revocation exists to
  remove someone who might not be the real user.
* Someone who steals a user's session cookie, and uses it after it
  expires but within the grace period, could still plant a stash for that
  user. Stealing a live one gives full access anyway.
