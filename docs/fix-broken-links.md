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
`,broken-links/SITE/proposals-TIME.tsv`. Delete any lines there that you don't
like, and then make the changes:

```sh
script/fix_broken_links --apply-newest     # Use the newest proposals
script/fix_broken_links --apply-file FILE  # Use this file
```

You can instead use `--apply` to make changes as it finds them, without review.
Either way, it then reads each project back from the site, and says `VERIFIED`
only if the new link is there and the old one isn't.

If you ask for something unclear (e.g., `--apply-newest` with a project ID), it
says so and does nothing.

Add `--production` to any of these to use the real site. See
[Running it every day](#running-it-every-day) for when to use which.

## Running it every day

Each run continues where the last one stopped, so you can use the same command
every day. The site must already have the `replace_links` rake task (see
[What you need](#what-you-need)). Try each of these on staging first, by omitting
`--production`.

### With review

Start with this. The first command changes nothing on the site:

```sh
script/fix_broken_links --production --limit 4
```

Look at the proposals file that it names, delete any lines you don't like, and then
run the `--apply-file` command that it prints. Do that before the next day's run: a
project counts as checked even if you never apply its changes, so the script won't
propose them again until it has checked every other project.

### Without review

Our goal is to not need review. This finds replacements and makes the changes, one
project at a time:

```sh
script/fix_broken_links --production --limit 4 --apply
```

Switch to this once you've reviewed about 50 of the AI's replacements in a row without
rejecting any. (Their reasons say "found by AI". The number is a judgment, not a
measurement.) If you reject one, work out which check would have caught it, add
that check, and start counting again.

The checks described in [How it works](#how-it-works) still apply, and the site makes
its own (see [What happens on the site](#what-happens-on-the-site)). What they can't
tell is if a page that works, and is on a site we accept, really supports the
project's answer. The AI's replacements are the most likely to have that problem.

So look through a proposals file now and then; `--apply` writes them too. If a
change was wrong, undo it as described in
[What happens on the site](#what-happens-on-the-site).

Don't use `--no-ai` to avoid that risk. Projects still count as checked, so their
links that need the AI would wait until every other project has had its turn.

If a Heroku command fails, the script stops without counting that project as
checked, so the next run tries it again.

## What you need

* A development environment for this app. It doesn't use your database.
* `git` and `timeout` (from GNU coreutils). You don't need a GitHub account.
* To make changes: the `heroku` command, logged in, and a deployed version of
  this app that has the `replace_links` rake task.
* `compart`, set up as described below. (With `--no-compartment` you don't need it, but
  then hostile data is handled as you; see
  [Protecting your computer](#protecting-your-computer).)
* To use AI: `pi`, and an AI workspace, also described below.

## Setting up the worker's workspace

We run Git, and parse web pages, in a compartment in `,broken-links/worker`. `compart`
asks you to confirm a new workspace, and the script can't answer for you, so do this
once:

```sh
mkdir -p ,broken-links/worker
(cd ,broken-links/worker && compart sh true)
```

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
   silver, then passing, least recently edited first. It does projects that
   it has never checked before any others. Once there are no more of those, it redoes
   projects, oldest check first, but not any it checked in the last 30 days. (It keeps
   those dates in `,broken-links/SITE/state.json`, so don't delete that.) The site can't list projects with only a
   baseline badge this way, so name those by ID.
2. It checks the links in use with the same code as the site. If a server
   says a page isn't there (404 or 410), and says so again when we ask with a
   browser-like user agent, it's broken. We leave alone any link that fails some
   other way (e.g., no answer), since that could be an outage.
3. It tries rules, e.g., the file was renamed in Git's history, the same path
   is on the default branch, `README` is now `README.md`, the link omitted
   `/blob/BRANCH`, a documentation site now puts `/latest/` first, or the
   repository moved to the project's current one. If a project has no code of
   conduct, governance, security, or support file, we use the one in its owner's
   `.github` repository, as GitHub does. For GitHub, it makes a temporary clone without file contents, which
   usually takes seconds, and deletes it after each project. (We tried
   GitHub's API first, but without a token it allows only 60 requests an hour.)
4. If the project's own repository is gone (404 or 410), it stops there, and says
   how many links that affects. Its owner must fix that first, and the AI would
   have little to work with. Otherwise, it asks the AI about all of a project's remaining links at once (at most 15
   at a time), since what it learns about one often helps with the others. It
   gives the AI a worksheet: a text file with a block for each link, where the AI
   fills in the new URL (or `NONE`) and why. Each block already has what we
   could learn, e.g., every answer that cites the link, whether the repository is
   archived, the commit that removed the file and the links it added, and what
   the file last said (some end up as a note that says where it went).
   Keeping each answer next to its question makes them hard to mix up. We ignore
   any block that's missing, repeated, or changed.
   The AI has 10 minutes, plus 2 minutes per link. If that runs out, we stop it and
   use what it had finished. We remember answers for 30 days. If it found where a
   page went, we also use that for other projects that cite the same page, if we'd
   accept it for them.
   The AI gets its own copy of each clone, so it can't change ours. We don't share a
   clone that's over 500 MB.
5. It checks every new URL. It must work now, and not merely redirect to a
   front page. If the site claims that every page exists, we don't believe it.
   The AI's answer must also be a specific page on a site we accept:
   * the old link's site, or the project's own repository or website,
     including other hosts in those sites' registered domains (e.g.,
     `www.example.org` and `docs.example.org`), unless we know that the domain's
     hosts have different owners,
   * a site that the project's entry links to, if part of the host's name is the
     repository's or its owner's name, or
   * a site that the commit that removed the old file points to, in its message or
     in lines it added. On GitHub, that's only the exact repository.

   If the old link was probably a page for people, we also refuse raw data (JSON, XML,
   or YAML) as the AI's answer. Data is fine if the old URL looks like data too (e.g.,
   it ends in `.json`), or if GitHub shows it in a page.

   We never link to archives. The worksheets, and what the AI said, are in
   `,broken-links/ai.log`.
6. It compares the new page with the Internet Archive's newest copy of the old
   one, whether a rule or the AI found the new page. If they share less than 50% of
   their text, we refuse the new page. (See `lib/broken_links/saved_copy.rb` for why
   it's 50%.) If there's no usable copy, or the old link was to GitHub (where Git
   tells us more), we depend on the other checks.

   If we refuse a page in step 5 or 6, we say why, and write it to
   `,broken-links/SITE/refused-TIME.tsv`. Some of those are right (e.g., a page that
   was rewritten), so they're worth a look if you have time.
7. If nothing passes, it leaves the link alone. The site's own checks will
   eventually warn the owner.

Don't expect it to fix every link. We want to fix enough that people can handle
the rest. If it "fixes" nearly all of them, be suspicious: the AI may be finding
pages that merely sound right.

It never changes a project's repository URL, since the owner must decide that. It
changes the home page (`homepage_url`) only if all of these are true:

* A server says the old one isn't there (404 or 410).
* The project's repository is on GitHub, works, and isn't archived.
* The repository's website, according to GitHub ("Website" in the "About" box on
  its page), isn't the repository itself, and passes the checks in step 5. It also
  mustn't redirect to another domain.

We never ask the AI about a home page.

## Protecting your computer

This script runs on your computer, as you, and what it reads may be hostile: projects'
text, web pages, Git repositories, and what the AI says after reading those. So:

* Git, and the parser for web pages, run in a compartment. They're large C programs that
  read whatever a stranger's server sends, so they're the biggest risk. We start one
  worker there, when we first need it, and send it requests. If it were hijacked, it could
  give us wrong answers, but it couldn't change your files or use your Heroku login,
  though it could read a few settings files, such as `~/.bashrc`.
* The AI runs in its own compartment. It sees only its workspace and its RAM, and we
  check every answer (see step 5). It can't change our files, or the clones that we check
  its answers with.
* When we copy a clone for the AI, we never follow a symbolic link, so a hijacked worker
  can't use one to give your files to the AI.
* We never check out a repository's files, or run anything in it. Git ignores your own
  configuration, uses no passwords, and connects only by HTTPS.
* We limit time, how much we read from Git (100 MB) and from a web page (1 MB), and the
  largest file in a clone (5 GB) or that the AI can write (1 GB).
* We don't connect to private addresses for a link or a page.
* What we show can't control your terminal: we replace control characters with `?`. The
  file `,broken-links/ai.log` has whatever the AI said, so read it with `less` or an
  editor, not `cat`.
* If a project's data causes an error, we report that, skip the project, and go on.
* Only `--apply`, `--apply-file`, and `--apply-newest` change the site. It checks each change itself, and
  accepts only a simple `http` or `https` URL.

This lowers the risk, but doesn't remove it. The rest of the script runs as you, because
it starts the compartments, and needs your Heroku login to change the site. It still gets
web pages and handles projects' text, but that's mostly in Ruby, which is much less prone to
memory-safety bugs than C. So keep Ruby and our gems updated.

## Temporary files are in RAM

To avoid wearing out your storage, we put clones, and the AI's files for each
request, in `/dev/shm` (RAM) if we can:

* Our clones are in the worker's compartment's `/dev/shm`, in `clones`.
* The AI's files are in its own compartment's `/dev/shm`.

Outside a compartment, its `/dev/shm` is another directory, which `compart path /dev/shm`
names if you run it in that workspace.

We put a clone in `,broken-links/worker/clones` instead if its main file would be over
400 MB, or if there isn't enough RAM. We learn that a repository is that big only
by trying, so we download some of it twice. If `compart` can't tell us where its
`/dev/shm` is, or its policy sets `ephemeral` to `yes`, that one's files are on disk.

We delete these files as we go, even if you press Control-C. If something kills the script
outright (e.g., `kill -9`), they use RAM until you delete them or reboot.

## What happens on the site

The script runs `rake replace_links` on Heroku once for each project, with all of
its changes. The site makes every change it can, and saves the project once,
so its history gets at most one new version. It says what it did with each
change: `CHANGED` or `REJECTED (reason)`. It rejects a change if the field
no longer has that link, or if the change would affect anything else in the
text. It doesn't change any answers, the project's "last updated" time, or
notify its owner. The script then checks the project's public JSON, and shows
each `CHANGED` as `VERIFIED` or `NOT VERIFIED`.

Heroku's connection to the site sometimes fails, so the script tries up to 3
times. That's safe even if an earlier try made the changes: the site rejects
them the second time, and the script shows `VERIFIED (reason)` because the new
links are there.

The new version in the project's history (from PaperTrail) has
`whodunnit` 0. To undo a change, make a file like the proposals file (including
its header line) with the old and new URLs swapped, and use `--apply-file`.
That works only if the old URL is one we'd accept (e.g., `http` or `https`).

Deploying to staging reloads its database from production, so that removes any
changes you tried there.
