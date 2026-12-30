# Fixing broken links

Projects' justifications cite many URLs as evidence, and over time many of
those pages move. `script/fix_broken_links` finds broken links, looks for
where each page went, and (only if you ask) changes the links.
See [the broken-link checking plan](broken_link_checking_plan.md) for what
the site itself does about broken links.

## Quick start

Run it from the top directory of this repository, outside any compartment.
By default it uses the staging site and changes nothing:

```sh
script/fix_broken_links --no-ai --limit 2  # Try it, without AI
script/fix_broken_links                    # Do the next 5 projects
script/fix_broken_links 126 223            # Do these projects
script/fix_broken_links --help
```

It shows each change it would ask for, and writes them to
`,broken-links/SITE/proposals-TIME.tsv`. To make those changes, give it that
file (first delete any lines you don't like):

```sh
script/fix_broken_links --apply-file FILE
```

You can instead use `--apply` to make changes as it finds them. Add
`--production` to any of these to use the real site.

## What you need

* A development environment for this app. It doesn't use your database.
* `git` and `timeout` (from GNU coreutils). You don't need a GitHub account.
* To make changes: the `heroku` command, logged in, and a deployed version of
  this app that has the `replace_links` rake task.
* To use AI: `compart` and `pi`, set up as described below.

## Setting up the AI's workspace

We run `compart pi -p PROMPT` in `,broken-links/ai`, so the AI has its own
compartment and can't see or change this repository. `compart` asks you to
confirm a new workspace, and the script can't answer for you, so do this once:

```sh
mkdir -p ,broken-links/ai
cd ,broken-links/ai
compart pi -p 'Run "curl -sL https://github.com/ossf/scorecard" and tell me if it worked.'
```

If that didn't work, give that workspace's policy access to read websites
(see `compart policy`). The AI uses `gh` only if `GH_TOKEN` is set in its
compartment. It needs no way to change anything, so if you give it a token, use
one that can only read public data.

## How it works

1. It reads projects from the site's public JSON, a page at a time: gold,
   silver, then passing, least recently edited first. It skips projects it did
   in the last 30 days. The site can't list projects with only a
   baseline badge this way, so name those by ID.
2. It checks the links in use with the same code as the site. If a server
   says a page isn't there (404 or 410), it's broken. If we got some other
   failure (e.g., no answer), it's broken only if it also fails on a later
   day, so run the script again then.
3. It tries rules, e.g., the file was renamed in Git's history, the same path
   is on the default branch, or the repository moved to the project's current
   one. For GitHub, it makes a temporary clone without file contents, which
   usually takes seconds, and deletes it after each project. (We tried
   GitHub's API first, but without a token it allows only 60 requests an hour.)
4. If no rule works, it asks the AI, and waits up to 10 minutes for an answer.
   It remembers answers for 30 days. If a commit removed the file, we tell the
   AI about that commit, since its message often says where things went.
   We also give it the clone (`repo.git` in its workspace), or a clone of the
   project's repository if the link wasn't to a GitHub repository. To avoid
   writing it twice, we use hard links for its objects. We copy only its small
   files (e.g., `config`), so the AI can't make our Git commands do something
   else. So the AI's workspace must be on the same filesystem as
   `,broken-links/`.
5. It checks every new URL. It must work now, and not merely redirect to a
   front page. If the site claims that every page exists, we don't believe it.
   We accept the AI's answer only if it's a specific page on the old link's
   site or in the project's own repository or website, including other hosts in
   those sites' registered domains (e.g., `www.example.org` and
   `docs.example.org`), unless we know its hosts have different owners. Its website can be any
   site that its entry links to, if part of the host's name is the repository's
   or its owner's name. We never use archives. If we refuse the AI's answer, we
   say what it was and why, and write it to `,broken-links/SITE/refused-TIME.tsv`.
   What the AI says about each link is in `,broken-links/ai.log`.
6. If nothing passes, it leaves the link alone. The site's own checks will
   eventually warn the owner.

It never changes a project's home page or repository URL, since the owner
must decide those.

## What happens on the site

The script runs `rake replace_links` on Heroku once for each project, with all of
its changes. The site makes every change it can, and saves the project once,
so its history gets at most one new version. It says what it did with each
change: `CHANGED` or `REJECTED (reason)`. It rejects a change if the field
no longer has that link, or if the change would affect anything else in the
text. It doesn't change any answers, the project's "last updated" time, or
notify its owner.

The new version in the project's history (from PaperTrail) has
`whodunnit` 0. To undo a change, make a file like the proposals file (including
its header line) with the old and new URLs swapped, and use `--apply-file`.
That works only if the old URL is one we'd accept (e.g., `http` or `https`).
