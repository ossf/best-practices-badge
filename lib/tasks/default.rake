# frozen_string_literal: true

# Copyright 2015-2017, the Linux Foundation, IDA, and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

# Rake tasks for BadgeApp

# If you use our standard development environment you usually
# don't need to prefix commands with "bundle exec" or "bin/" to ensure
# you're running in the correct Ruby virtual environment. That's because
# the rbenv system that we install makes those prefixes optional,
# eliminating the risk of forgetting them during development.
# However, rake tasks that *might* be run in the CI, staging, or production
# generally *must* include "bundle exec", because we don't run rbenv
# there. We use rbenv only as a development-time convenience, and try to
# minimize what we install in production, and we try to make our
# CI system similar to production.

require 'English'
require 'json'
require 'open3'
require 'strscan'
require 'yaml'
require 'bundler'

# ---------------------------------------------------------------------
# EVERY TASK WITH A BODY MUST SAY WHETHER IT NEEDS RAILS.
#
#   task foo: :environment do ... end   # uses models, Rails.root, ...
#   task foo: :no_rails    do ... end   # shells out, lints, moves files
#
# The Rakefile loads this file WITHOUT booting Rails, and boots only if
# the task you asked for needs it. That is worth six seconds on every
# invocation, and it is why "rake deploy_production" runs on a machine
# with no development environment at all.
#
# Saying nothing is not an option: "rake" refuses to run until the
# question is answered, naming the task. It also refuses if a task
# claims ":no_rails" and its body mentions Rails or a model. Both checks
# live in the Rakefile.
#
# Three things to know when adding one:
#
# * A "file" task cannot take the marker. Rake::Task#timestamp returns
#   Time.now, so a plain task as a file task's prerequisite would make it
#   out of date on every run. They are exempt, and so are tasks with no
#   body at all, which are pure prerequisite lists.
#
# * If your body INVOKES another task rather than depending on it, say
#   Rake::Task['db:migrate'].invoke, the marker cannot see it. Declare
#   ":environment" yourself in that case.
#
# * If your code must run after Rails and its gems have defined THEIR
#   tasks, because it enhances one of them, wrap it in
#   "after_rails_tasks do ... end". At file scope it would run too early,
#   and Rake::Task['whatever'] would raise.
#
# See the Rakefile for the mechanism and
# docs/build-environment-staleness.md for why.
# ---------------------------------------------------------------------

# The work "rake default" does, split three ways, because CI runs the
# halves as separate jobs at the same time and a developer runs all of
# it with one word. Every list below is built from these constants, so
# "rake default" cannot come to mean something different from what CI
# runs; see docs/build-environment-staleness.md.
#
# Getting Ruby and the gems in place. Not checks, but nothing else
# works without them.
PREFLIGHT = %w[
  rbenv_rvm_setup
  bundle
].freeze

# STATIC: settled by the commit. The same tree gives the same answer for
# ever, so these need to run once per commit and no more. That is what
# lets them move to their own parallel job, and what lets staging and
# production skip them: those branches are reached only by
# fast-forwarding main, which has already run every one of them.
#
# whitespace_check leads deliberately, and "rake default" also names it
# ahead of everything so it fails early. AI assistants just can't help
# but add whitespace at the end of lines.
STATIC_CHECKS = %w[
  whitespace_check
  ruby_syntax
  generate_criteria_doc
  rubocop
  markdownlint
  rails_best_practices
  yaml_syntax_check
  circleci_config_check
  gitignore_check
  codeql_version_check
  dependabot_gems_check
  dependabot_ignore_review_check
  ruby_version_matches_lock
  renovate_patterns_match
  html_from_markdown
  eslint
  report_code_statistics
].freeze

# DYNAMIC: not settled by the commit. percent_gems_up_to_date reads
# rubygems.org, which moves underneath an unchanged commit, so it is a
# fact about now rather than about the code. That is exactly the moment
# we want to be told, so it runs on every build, deploys included.
#
# bundle_audit used to be here for the same reason: it also reads
# something (an advisory database) that moves independently of the
# commit. But that meant a newly disclosed vulnerability, unrelated to
# whatever a pull request actually changed, could fail that pull
# request's build, or an unrelated deploy. It now runs on its own daily
# schedule instead, in .github/workflows/bundle_audit.yml, which files
# or updates a GitHub issue rather than failing a build. "rake
# bundle_audit" below still works for a manual, local check.
#
# The tests belong here for the same reason rather than by analogy: a
# green suite is not a property of the commit alone. Re-running it is
# how flapping is noticed, and it is the last thing standing between a
# deploy and production.
#
# test:optimized runs the regular tests (parallelized) and then the
# system tests (serial).
DYNAMIC_CHECKS = %w[
  percent_gems_up_to_date
  ruby_version_deployable
  test:optimized
].freeze

# Everything, which is what a developer wants from one word, and what
# runs on a machine with no CI to split the work across. Defined from
# the two halves so it cannot drift from what CI actually runs.
DEFAULT_TASKS = %w[notice whitespace_check static_checks dynamic_checks].freeze
task(:default).clear.enhance(DEFAULT_TASKS)

# Rails' own railties/lib/rails/test_unit/testing.rake, loaded by the
# Rakefile's later "Rails.application.load_tasks", does "task default:
# :test". That "task" call does not know :default is already ours: Rake
# merges prerequisites for a task defined twice rather than replacing
# them, so it silently appends :test after DEFAULT_TASKS instead of
# overriding it. The symptom was "rake" quietly running the regular test
# suite a second time (via Rails' in-process runner, so with none of
# test:optimized's output) after everything else had already passed.
# Reasserting our own list here, once Rails has had its say, is what
# undoes that append. See the Rakefile for after_rails_tasks.
after_rails_tasks do
  task(:default).clear.enhance(DEFAULT_TASKS)
end

desc 'Checks settled by the commit; CI runs these in a parallel job'
task(:static_checks).clear.enhance(PREFLIGHT + STATIC_CHECKS)

desc 'Tests, and checks whose answer changes without the code changing'
task(:dynamic_checks).clear.enhance(PREFLIGHT + DYNAMIC_CHECKS)
# Temporarily removed fasterer
# Waiting for Ruby 2.4 support: https://github.com/seattlerb/ruby_parser/issues/239
# Temporarily removed railroader because of local install problems;
# it's still run by the CI for every pull request

# There used to be a "ci" task here, a second shorter list of checks.
# Nothing referenced it: not .circleci/config.yml, not the GitHub
# workflows, not the documentation. It still named
# license_finder_report.html, which left "rake default" some time ago,
# and railroader, which is not in the default list either. A second list
# of what CI runs, which CI does not run, is a claim that quietly stops
# being true. What CI runs is "rake static_checks" and
# "rake dynamic_checks", both defined above.

# Simple smoke test to avoid development environment misconfiguration
desc 'Ensure that rbenv or rvm are set up in PATH'
task rbenv_rvm_setup: :no_rails do
  # Skip this check in CI environments where Ruby is managed differently
  next if ENV['CI']

  path = ENV.fetch('PATH', nil)
  if !path.include?('.rbenv') && !path.include?('.rvm') && !path.include?('.asdf')
    raise StandardError, 'Must have rbenv or rvm in PATH'
  end
end

# Do a quick check of Ruby syntax, takes only ~2 sec in most cases
desc 'Check for ruby syntax problems on **.rb files modified last 7 days'
task ruby_syntax: :no_rails do
  # Temporary files and directories are prefixed with a comma (AGENTS.md
  # convention). '.rubocop.yml' has the rubocop equivalent; keep them in sync.
  #   -name ",*"     exclude comma-prefixed files (any depth)
  #   -path "*/,*"   exclude files under a comma-prefixed directory, top-level
  #                  (',*/') or nested ('app/,tmp/'). It matches an adjacent
  #                  "/,", so a path that merely contains a comma inside one
  #                  component (e.g. "app/foo,bar/") is not excluded.
  # The `ruby -c` command only checks one file, so re-invoke for each file.
  # Do checks in parallel to speed results.
  puts 'Checking ruby syntax in files modified in the last 7 days...'
  sh 'find . -name "*.rb" ! -name ",*" ! -path "*/,*" ! -path "./temp/*" ' \
     '-mtime -7 -print0 | xargs -0 -L 1 -P $(nproc) ruby -c > /dev/null'
end

desc 'Run Rubocop'
task rubocop: :no_rails do
  # The default configuration is in .rubocop.yml
  sh 'bundle exec rubocop'
end

desc 'Run rails_best_practices with options'
task rails_best_practices: :no_rails do
  # The config file (config/rails_best_practices.yml) controls which checks
  # are enabled/disabled. File-exclusion and mode flags must be passed on
  # the command line — the YAML 'exclude:' key is silently ignored by the gem.
  # tmp/ is excluded by the gem's built-in defaults; the others are not.
  sh 'bundle exec rails_best_practices ' \
     '--features --spec --without-color ' \
     '--exclude "temp/,railroader/,/,"'
end

desc 'Setup railroader if needed'
task 'railroader/bin/railroader' => :no_rails do
  # "gem install" doesn't honor Gemfile.lock, so use git clone + bundle install
  sh 'mkdir -p railroader'
  sh 'cd railroader; ' \
     'git clone --depth 1 ' \
     'https://github.com/david-a-wheeler/railroader.git ./ ; ' \
     'cp ../.ruby-version .; bundle install'
end

desc 'Run railroader'
task railroader: ['railroader/bin/railroader', :no_rails] do
  # TEMPORARY: DISABLE
  # Disable pager, so that "rake" can keep running without halting.
  # sh 'bundle exec railroader --quiet --no-pager'
  # Workaround to run correct version of railroader & its dependencies.
  # We have to set BUNDLE_GEMFILE so bundle works inside the rake task
  sh 'cd railroader; BUNDLE_GEMFILE=$(pwd)/Gemfile bundle exec bin/railroader --quiet --no-pager $(dirname $(pwd))'
end

desc 'Run bundle if needed'
task bundle: :no_rails do
  sh 'bundle check || bundle install'
end

# NOTE: We've had some trouble with bundle doctor, so it might
# not be run by default.
desc 'Run bundle doctor - check for some Ruby gem configuration problems'
task bundle_doctor: :no_rails do
  sh 'bundle doctor'
end

desc 'Report code statistics'
task report_code_statistics: :no_rails do
  verbose(false) do
    sh 'script/report_code_statistics'
  end
end

# Helper function to check network availability
def network_available?
  require 'socket'
  Socket.tcp('github.com', 443, connect_timeout: 5) { true }
rescue StandardError
  false
end

# rubocop:disable Metrics/BlockLength
desc 'Run bundle-audit - check for known vulnerabilities in dependencies'
task bundle_audit: :no_rails do
  # rubocop:disable-next Metrics/MethodLength
  def bundle_audit_update_successful?
    max_retries = 4
    current_try = 0

    while current_try < max_retries
      cmd_options = { out: File::NULL, err: File::NULL }
      if system('bundle exec bundle audit update', cmd_options)
        puts 'Successful bundle audit update.' if verbose
        return true
      end

      current_try += 1
      remaining = max_retries - current_try
      if verbose
        puts "Bundle audit update failed. Number of tries left=#{remaining}"
      end
      sleep 2 if current_try < max_retries
    end

    if verbose
      puts 'Bundle audit update failed after multiple attempts. Skipping.'
    end
    false
  end

  # If SKIP_BUNDLE_AUDIT set, skip `bundle audit` to allow other checks.
  next if ENV['SKIP_BUNDLE_AUDIT']

  apply_bundle_audit =
    if network_available?
      if verbose
        puts 'Have network access, trying to update ' \
             'bundle-audit database.'
      end
      bundle_audit_update_successful?
    else
      if verbose
        puts 'Cannot update bundle-audit database; ' \
             'using current data.'
      end
      true
    end

  if apply_bundle_audit
    # Sometimes there are vulnerability reports that aren't exploitable in
    # our system. When upgrading isn't easy, we'll identify those cases
    # (and rationale) in the file .bundler-audit.yml
    sh 'bundle exec bundle audit check'
  end
end
# rubocop:enable Metrics/BlockLength

# We don't normally print a list of out-of-date gems, that would create
# a lot of output that is normally useless. The developer can always run
# "bundle outdated" if that's important.
desc 'Report percentage of gems that are up-to-date if network available'
task percent_gems_up_to_date: :no_rails do
  if network_available?
    begin
      bundle_list_output = `bundle list 2>/dev/null`
      if $CHILD_STATUS.success?
        total_gems =
          bundle_list_output.lines.count do |line|
            line.match?(/^\s+\*\s/)
          end
        outdated_output = `bundle outdated 2>/dev/null`
        outdated_count =
          $CHILD_STATUS.success? ? 0 : count_outdated_gems(outdated_output)
        up_to_date = total_gems - outdated_count
        percent =
          if total_gems.zero?
            100.0
          else
            (up_to_date.to_f / total_gems * 100).round(1)
          end

        puts "Gem stats: out-of-date=#{outdated_count}, " \
             "up-to-date=#{up_to_date}, total=#{total_gems}, " \
             "%up-to-date=#{percent}%"
      else
        puts 'Unable to determine total gem count'
      end
    rescue StandardError => e
      puts "Error checking gem status: #{e.message}"
    end
  else
    puts 'Network not available, skipping gem status check'
  end
end

# Helper function to count outdated gems from bundle outdated output
def count_outdated_gems(outdated_output)
  lines = outdated_output.lines
  gem_header_index = lines.find_index { |line| line.start_with?('Gem') }
  gem_header_index ? lines.length - gem_header_index - 1 : 0
end

# Use markdownlint to examine the usual markdown files.
# NOTE: If you don't want mdl to be run on a markdown file, rename it to
# end in ".markdown" instead.  (E.g., for markdown fragments.)
desc 'Run markdownlint (mdl) - check for markdown problems on **.md files'
task markdownlint: :no_rails do
  # The default configuration is in .mdlrc + style config/markdown_style.rb
  # Exclude comma-prefixed files and directories (see ruby_syntax for why
  # both patterns are needed)
  sh 'find . -name "*.md" ! -name ",*" ! -path "*/,*" ' \
     '! -path "./tmp/*" ! -path "./temp/*" ! -path "*/.*" ' \
     '-print0 | xargs -0 bundle exec mdl'
end

# The tool is called mdl, so let "rake mdl" work too. No body, so it
# needs no ":no_rails" of its own: the Rakefile decides a bodiless task
# from what it depends on, and markdownlint says ":no_rails" already.
desc 'Alias for markdownlint'
task mdl: :markdownlint

# Apply JSCS to look for issues in JavaScript files.
# To use, must install jscs; the easy way is to use npm, and at
# the top directory of this project run "npm install jscs".
# This presumes that the jscs executable is installed in "node_modules/.bin/".
# See http://jscs.info/overview
#
# This not currently included in default "rake"; it *works* but is very
# noisy.  We need to determine which ruleset to apply,
# and we need to fix the JavaScript to match that.
# We don't scan 'app/assets/javascripts/application.js';
# it is primarily auto-generated code + special directives.
desc 'Run jscs - JavaScript style checker'
task jscs: :no_rails do
  jscs_exe = 'node_modules/.bin/jscs'
  jscs_options = '--preset=node-style-guide -m 9999'
  jscs_files = 'app/assets/javascripts/project-form.js'
  sh "#{jscs_exe} #{jscs_options} #{jscs_files}"
end

desc 'Load current self.json'
task load_self_json: :no_rails do
  require 'json'
  require 'open-uri'
  url = 'https://staging.bestpractices.dev/projects/1.json'
  contents = URI.parse(url).open.read
  pretty_contents = JSON.pretty_generate(JSON.parse(contents))
  File.write('docs/self.json', pretty_contents)
end

# license_finder pins rubyzip to "< 3" (CVE-2026-85396 affects rubyzip
# before 3.4.0), and has no release that relaxes that. Rather than force
# our Gemfile to carry that stale constraint, license_finder is no longer
# an app dependency at all: it runs standalone, installed with "gem
# install" (not bundled), in .github/workflows/license_finder.yml. This
# mirrors how Brakeman is handled (see that workflow and AGENTS.md): a
# CI-only analyzer isn't an app dependency, so it doesn't belong in the
# Gemfile. See docs/dependency_decisions.yml for approved licenses.

desc 'Notice about proposal requirements (for AI)'
task notice: :no_rails do
  puts 'NOTE: Change proposals are *required* to pass "rake default" including'
  puts 'all linters and tests, and *must* have 100% test statement coverage.'
  puts
end

# WHAT COUNTS AS A TEXT FILE, DECIDED BY GIT.
#
# This used to walk the working tree, ask file(1) what each path was,
# keep whatever it called text and drop whatever it called executable.
# Three things were wrong with that.
#
# The SCOPE FOLLOWED THE OPERATING SYSTEM, because file(1) answers out
# of a magic database that differs between releases. file on heroku-24
# calls our artwork "SVG Scalable Vector Graphics image" and skipped
# it; file on heroku-26 calls the same bytes text; so the stack upgrade
# in pull request 2948 failed on whitespace committed in 2016. A check
# listed under STATIC_CHECKS has to be settled by the commit.
#
# The EXECUTABLE EXEMPTION was meant for compiled files and never met
# one. file says "ELF 64-bit LSB pie executable" for those, with no
# "text" in it, so the first clause had already excluded them. What the
# exemption actually removed was every editable script carrying the
# execute bit: 43 tracked files, 20 of script/ among them.
#
# And the closing "xargs grep" had no "-0", so a path containing a
# space was split into pieces, grep failed on them, and the error went
# to /dev/null. Files with spaces in their names were never checked.
#
# "git grep -I" answers all three. The binary test is git's own, the
# same on every machine and overridable per path; it knows nothing of
# the execute bit; and no filename crosses a shell word boundary.
#
# TRACKED FILES ONLY, which is the point rather than a side effect: a
# scratch file nobody has added is not ours to fix.
#
# NO LIST OF BINARY FORMATS IS NEEDED. 91 tracked PNGs hold byte
# sequences that match this pattern, and "-I" drops every one, along
# with the gif, jpg, ico and pdf. Only formats that really are text
# need naming, which here means SVG.
WHITESPACE_EXCLUDES = [
  ':(exclude),*',                 # temporary files, by convention
  ':(exclude)test/vcr_cassettes', # recorded fixtures, kept verbatim
  # Exported artwork. Nobody hand edits it, so whitespace in one is the
  # exporter's business, not a bug anyone could act on; rewriting
  # generated files to satisfy a linter is the wrong way round.
  #
  # ".gitattributes" saying "*.svg binary" would also work, and is a
  # bigger hammer than it looks: it turns every SVG change into
  # "Bin 39200 -> 39201 bytes" in git diff and on GitHub. This
  # exclusion belongs to this check, not to the whole repository.
  ':(exclude)*.svg'
].freeze

desc 'Check for trailing whitespace in all text files.'
task whitespace_check: :no_rails do
  puts 'Checking for trailing whitespace...'
  # git grep exits 1 when it matches nothing, which is the good case
  # here, so the output is what is judged rather than the status.
  excludes = WHITESPACE_EXCLUDES.map { |path| "'#{path}'" }.join(' ')
  output = `git grep -I -l -e '[[:space:]]$' -- #{excludes}`

  if output.empty?
    puts 'No trailing whitespace found.'
  else
    puts 'Trailing whitespace found in these files:'
    puts output
    exit 1
  end
end

desc 'Check YAML syntax (except project.yml, which is not straight YAML)'
task yaml_syntax_check: :no_rails do
  # Don't check "project.yml" - it's not a straight YAML file, but instead
  # it's processed by ERB (even though the filename doesn't admit it).
  puts 'Checking YAML syntax...'

  # Exclude comma-prefixed files and directories (see ruby_syntax for why
  # both patterns are needed)
  find_cmd = "find . -name '*.yml' ! -name 'projects.yml' ! -name ',*' " \
             "! -path '*/,*' " \
             "! -path './railroader/*' ! -path './vendor/*' ! -path './tmp/*' " \
             '-exec bundle exec yaml-lint {} + 2>&1'

  output = `#{find_cmd}`
  exit_status = $CHILD_STATUS.exitstatus

  if exit_status.zero?
    puts 'YAML syntax check completed successfully.'
  else
    puts 'YAML syntax check failed:'
    puts output
    exit exit_status
  end
end

# CircleCI parses ".circleci/config.yml" at a layer ABOVE YAML, where a
# doubled less-than sign opens one of its own parameter expressions. It
# scans forward for the matching doubled greater-than and, not finding
# one, rejects the entire file with "Expressions must be less than 2048
# characters" reported against the top of the enclosing step.
#
# Two shell constructs open with exactly that pair, here-strings and
# here-documents, and both are natural things to write in a "command:"
# block. Neither survives. Comments inside a command block do not
# survive either, because CircleCI parses the whole string and does not
# know that the shell would have ignored part of it.
#
# None of this is visible to "rake yaml_syntax_check": the file is
# perfectly good YAML. The "circleci" CLI would catch it with
# "circleci config validate", but that is another tool to install and
# keep current, and this is a grep.
#
# A genuine CircleCI expression is still allowed, so that a
# parameterized executor remains available: see
# docs/build-environment-staleness.md.
desc 'Check .circleci/config.yml for shell syntax CircleCI misreads'
task circleci_config_check: :no_rails do
  path = '.circleci/config.yml'
  puts "Checking #{path} for CircleCI expression traps..."
  raise StandardError, "Missing #{path}" unless File.exist?(path)

  # The only legitimate use of the pair: opening a reference to a
  # CircleCI parameter or pipeline value.
  allowed = /\A<<\s*(parameters|pipeline)\./
  offenders =
    File.readlines(path).each_with_index.filter_map do |line, index|
      found = line.enum_for(:scan, /<</).map { Regexp.last_match.begin(0) }
      next if found.empty? || found.all? { |at| line[at..].match?(allowed) }

      [index + 1, line.strip]
    end

  if offenders.empty?
    puts 'CircleCI config check completed successfully.'
  else
    puts 'ERROR: a doubled less-than sign in .circleci/config.yml.'
    puts 'CircleCI reads it as the start of a parameter expression and'
    puts 'rejects the whole file. Shell here-strings and here-documents'
    puts 'open with it; so rewrite them (awk, or a pipe), and describe'
    puts 'the characters in comments rather than spelling them out.'
    offenders.each do |line_number, text|
      puts "  #{path}:#{line_number}: #{text}"
    end
    exit 1
  end
end

# .gitignore ignores dot paths by default (".*"), which is the right
# default for credentials and editor state, and then re-includes the dot
# paths that are real configuration. That list has to stay complete, and
# nothing about an incomplete one is visible day to day: ignore rules do
# not apply to files git already tracks, so a tracked file whose entry is
# missing keeps working. The bill comes due later, when the file is
# deleted and restored, or when a new file lands beside it: git status
# never mentions it and git add refuses it, so it looks committed while
# never leaving the machine it was written on. That is the failure this
# catches, and it applies to any ignore rule, not just ".*" (/tmp and
# ",*" each hide a tracked file too, and each has its own exception).
#
# Being tracked and being ignored is the contradiction, so ask git both
# questions and intersect the answers.
desc 'Check no tracked file is covered by an ignore rule'
task gitignore_check: :no_rails do
  puts 'Checking that no tracked file is ignored...'
  tracked = `git ls-files -z`
  unless $CHILD_STATUS.success?
    raise StandardError, 'git ls-files failed; not a git work tree?'
  end
  raise StandardError, 'git ls-files reported no files' if tracked.empty?

  # capture2 pumps stdin and stdout on separate threads. Feeding this
  # much input to a pipe we also read from would otherwise risk a
  # deadlock, on precisely the broken .gitignore that makes the output
  # large. check-ignore exits 0 when something matched, 1 when nothing
  # did, and 128 on a real error, so 1 is the answer we want.
  output, status = Open3.capture2(
    'git', 'check-ignore', '--no-index', '--stdin', '-z',
    stdin_data: tracked
  )
  if status.exitstatus > 1
    raise StandardError, "git check-ignore failed (#{status.exitstatus})"
  end

  offenders = output.split("\0").reject(&:empty?)
  if offenders.empty?
    puts 'No tracked file is ignored.'
  else
    puts 'ERROR: these files are tracked, yet .gitignore ignores them.'
    puts 'Deleting and restoring one, or adding a file beside it, will'
    puts 'fail silently. Add an exception ("!" line) for each, after'
    puts 'the rule that hides it. To see which rule that is, run:'
    puts '  git ls-files | git check-ignore --no-index --stdin -v'
    offenders.each { |file| puts "  #{file}" }
    exit 1
  end
end

# The CodeQL action's "init" step writes the version of itself into the
# config file it leaves in the work area, and the "analyze" step reloads
# that file and compares the two. A difference is fatal, reported as
# "Loaded a configuration file for version X, but running version Y", and
# there is no fallback: every language in the matrix fails.
#
# Nothing in a workflow file expresses that constraint, and the two steps
# are pinned by commit SHA on separate lines, which is precisely the shape
# an automated dependency bump edits one line of. Dependabot did, three
# times, because it keys actions by full path and so sees "init" and
# "analyze" as unrelated dependencies. .github/dependabot.yml now groups
# them, and this is the check that notices if they ever come apart
# regardless: a hand edit, a bad merge, or a future tool with the same
# blind spot.
#
# Only init and analyze are constrained. upload-sarif reads no config
# from init and is deliberately not checked here, so scorecard.yml stays
# free to move on its own schedule.
desc 'Check github/codeql-action init and analyze are pinned alike'
task codeql_version_check: :no_rails do
  path = '.github/workflows/codeql.yml'
  puts "Checking #{path} pins CodeQL init and analyze alike..."
  raise StandardError, "Missing #{path}" unless File.exist?(path)

  # Capture the SHA and the trailing "# vX.Y.Z" comment for each step, so
  # a mismatch can be reported in the terms the file is written in.
  pattern = %r{codeql-action/(init|analyze)@(\S+)\s*(?:\#\s*(\S+))?}
  pins =
    File.read(path).scan(pattern).to_h do |step, sha, tag|
      [step, [sha, tag]]
    end

  missing = %w[init analyze] - pins.keys
  if missing.any?
    raise StandardError,
          "No CodeQL #{missing.join(' or ')} step in #{path}"
  end

  if pins['init'].first == pins['analyze'].first
    puts "CodeQL version check completed successfully (#{pins['init'].last})."
  else
    puts 'ERROR: CodeQL init and analyze are pinned to different releases.'
    puts 'The analyze step reloads the config file init wrote and rejects'
    puts 'any version difference, so every language in the matrix fails.'
    puts 'Move both lines to the same commit SHA of github/codeql-action.'
    %w[init analyze].each do |step|
      sha, tag = pins[step]
      puts "  #{step}: #{sha} #{tag}"
    end
    exit 1
  end
end

# .github/dependabot.yml NAMES GEMS, AND A NAME THAT MATCHES NOTHING IS
# SILENT. Its bundler entry lists gems three ways: the Rails release train
# it groups, the gems whose minor bumps must leave the weekly batch, and
# the versions never to propose at all. Every one of those is a bare
# string compared against a dependency name, so a typo, a renamed gem, or
# a gem we dropped does not fail anything. It just quietly stops matching,
# and the protection it encoded is gone with no sign that it ever left.
#
# That is the same failure shape as an ignore rule hiding a tracked file:
# the mechanism keeps reporting success while doing nothing. So check that
# every name still refers to a real dependency.
#
# THE LOCKFILE, NOT THE GEMFILE, is the universe to check against. Four of
# the Rails gems the config groups (actioncable, actionmailbox, actiontext
# and activestorage) reach us through the development-only "gem 'rails'"
# and appear in no Gemfile line, which is exactly why they are named:
# before "allow: all" they were never offered an update at all.
#
# Wildcards are skipped. "*" is meant to match everything and would fail
# any name check by construction.
#
# STATIC: both files are in the tree, so no commit, no change.
DEPENDABOT_PATTERN_KEYS = %w[patterns exclude-patterns].freeze

desc 'Check .github/dependabot.yml only names gems we actually have'
task dependabot_gems_check: :no_rails do
  path = '.github/dependabot.yml'
  puts "Checking #{path} names real gems..."
  raise StandardError, "Missing #{path}" unless File.exist?(path)

  known = Bundler::LockfileParser.new(File.read('Gemfile.lock'))
                                 .specs.to_set(&:name)

  config = YAML.safe_load_file(path)
  bundler_entry =
    config['updates'].find { |u| u['package-ecosystem'] == 'bundler' }
  raise StandardError, "No bundler entry in #{path}" if bundler_entry.nil?

  # Each referenced name, paired with the setting it came from, so the
  # error can say where to look rather than only what is wrong.
  referenced = []
  bundler_entry.fetch('groups', {}).each do |group, rules|
    DEPENDABOT_PATTERN_KEYS.each do |key|
      rules.fetch(key, []).each do |name|
        referenced << ["groups.#{group}.#{key}", name]
      end
    end
  end
  bundler_entry.fetch('ignore', []).each do |rule|
    referenced << ['ignore', rule['dependency-name']]
  end

  offenders =
    referenced.reject { |_where, name| name.include?('*') }
              .reject { |_where, name| known.include?(name) }

  if offenders.empty?
    puts "All #{referenced.length} names in #{path} match a locked gem."
  else
    puts "ERROR: #{path} names gems that are not in Gemfile.lock."
    puts 'A name matching nothing does not fail, it just stops'
    puts 'protecting whatever it was written to protect. Remove the'
    puts 'entry, or fix the spelling. See the note in the Gemfile about'
    puts 'keeping these two files in step.'
    offenders.each { |where, name| puts "  #{where}: #{name}" }
    exit 1
  end
end

# THE REMINDER MUST NOT BLOCK THE MERGE IT REMINDS US ABOUT.
# Ignore entries in .github/dependabot.yml carry a REVIEW-BY date, because
# an ignore is silence and silence does not expire on its own. But a date
# that has passed is a question waiting for a human, and a question must
# never stand between us and an urgent merge: a security fix should not
# wait on an argument about vcr's licence.
#
# So an expired date reports and passes here, and the scheduled notifier in
# .github/workflows/dependabot_review.yml raises an issue about it instead,
# where it can wait without holding anything up. A MISSING date still
# fails, because that is a configuration error its author can fix in the
# same change.
#
# The work lives in the script so the notifier can run it without a bundle
# install; this task is the pipeline's view of the same answer.
#
# STATIC: the date moves, but the file does not.
desc 'Report Dependabot ignores whose review date has passed'
task dependabot_ignore_review_check: :no_rails do
  sh 'script/dependabot_review_due'
end

# THE RUBY VERSION IS IN TWO FILES AND HEROKU READS THE OTHER ONE.
# Gemfile says `ruby File.read('.ruby-version').strip`, so the two agree
# whenever "bundle install" last ran and stop agreeing the moment
# .ruby-version is edited alone. Heroku's support reference: "We install
# the Ruby version specified in your Gemfile.lock".
#
# Nothing else catches this. CI runs a plain "bundle install", so
# Bundler reconciles the lock in the working tree and the suite passes;
# "bundle check" reports satisfied even with BUNDLE_FROZEN=true, since
# frozen mode guards the gem set and not the recorded Ruby. Nothing is
# red until a deploy installs the OLD Ruby and meets a Gemfile
# demanding the new one.
#
# STATIC: both files are in the tree, so no commit, no change.
desc 'Check .ruby-version and Gemfile.lock name the same Ruby'
task ruby_version_matches_lock: :no_rails do
  puts 'Checking .ruby-version against Gemfile.lock...'
  wanted = File.read('.ruby-version').strip
  # "RUBY VERSION\n   ruby 3.4.1p0"; the patchlevel suffix is Bundler's
  # and is not part of what .ruby-version can say, so it is ignored.
  locked = File.read('Gemfile.lock')[/^RUBY VERSION\s*\n\s*ruby ([\d.]+)/, 1]

  if locked.nil?
    puts 'ERROR: Gemfile.lock has no RUBY VERSION section.'
    puts 'Gemfile names a Ruby, so the lock should record one. Run'
    puts '"bundle install" and commit the result.'
    exit 1
  elsif locked == wanted
    puts "Both name Ruby #{wanted}."
  else
    puts "ERROR: .ruby-version says #{wanted}, Gemfile.lock says #{locked}."
    puts 'Heroku installs the version in Gemfile.lock, so this deploys'
    puts 'the wrong Ruby, or fails when Bundler finds the Gemfile asking'
    puts "for #{wanted}. Run \"bundle install\" and commit Gemfile.lock"
    puts 'alongside the .ruby-version change.'
    exit 1
  end
end

# A Renovate matchString that matches NOTHING is silent. The proposal
# still arrives, carrying whatever the other patterns found, and the
# file the dead pattern was meant to move is simply left behind.
#
# That is not hypothetical. Pull request 2941 changed .ruby-version
# alone, because the lock's pattern began with "^", and Renovate
# compiles matchStrings with the "g" flag and no "m" (see
# lib/modules/manager/custom/regex/strategies.ts), so "^" there is the
# start of the FILE and not of a line. Gemfile.lock begins with "GEM",
# so the pattern could never match anything, ever, and nothing said so.
# ruby_version_matches_lock above caught the consequence one pull
# request later. This catches the cause before one is opened.
#
# THE ANCHORS ARE TRANSLATED RATHER THAN TRUSTED. Ruby's "^" and "$"
# match at every line, so testing these patterns as Ruby reads them
# would pass precisely the config Renovate ignores, which is the bug
# itself. "\A" and "\z" are Ruby's beginning and end of data, which is
# what "^" and "$" mean to Renovate.
#
# STATIC: the config and the files it names are both in the tree.
RENOVATE_CONFIG = '.github/renovate.json5'

# The string a JSON5 single-quoted literal denotes, quotes removed. A
# "\\d" in the file is a backslash and a "d", which is what a regex
# engine must receive.
def json5_unquote(literal)
  literal[1..-2].gsub(/\\(.)/) { Regexp.last_match(1) }
end

# The string literals of the array introduced by "<key>: [", read
# QUOTE AWARE and stopping at the "]" that closes that array.
#
# A cheaper "\[(.*?)\]" was wrong, and wrong in the way this whole task
# exists to catch: the Ruby patterns contain "[\d.]", so the lazy match
# stopped at a "]" that closes nothing, the truncated text held no
# complete literal, and the task then checked an empty list of patterns
# and reported success. A reader that cannot read the config raises
# instead, because silence is the failure being guarded against.
# True once the separators and the closing "]" have been consumed.
def json5_array_done?(scanner)
  scanner.skip(/[\s,]+/)
  !scanner.skip(/\]/).nil?
end

# The next literal of the array, or a raise. Anything that is not a
# string literal here is config this task cannot read, and reading
# nothing must not pass for finding nothing wrong.
def json5_next_literal(scanner, key)
  literal = scanner.scan(/'(?:[^'\\]|\\.)*'/)
  raise StandardError, "Cannot read #{key} in #{RENOVATE_CONFIG}" if
    literal.nil?

  json5_unquote(literal)
end

def json5_string_array(text, key)
  scanner = StringScanner.new(text)
  raise StandardError, "No #{key} in #{RENOVATE_CONFIG}" unless
    scanner.skip_until(/#{key}:\s*\[/)

  strings = []
  strings << json5_next_literal(scanner, key) until json5_array_done?(scanner)
  strings
end

# What "^" and "$" mean to Renovate, said the Ruby way.
JS_ANCHORS = { '^' => '\A', '$' => '\z' }.freeze

# A JavaScript regex source with its anchors translated. The ORDER of
# the alternatives is the whole trick: an escape pair and a character
# class are each consumed whole, before an "^" or "$" inside one can be
# seen, so "\^" stays escaped and the "^" of "[^abc]" keeps negating.
# Everything the pattern matches that is not an anchor maps to itself.
def js_anchors_to_ruby(pattern)
  pattern.gsub(/\\.|\[(?:\\.|[^\]])*\]|[\^$]/) do |token|
    JS_ANCHORS.fetch(token, token)
  end
end

# The tracked files a Renovate file pattern names. Slash delimiters
# mark it as a regex, which is the only form this config uses.
def renovate_matched_files(pattern, tracked)
  inner = pattern[%r{\A/(.*)/\z}m, 1]
  raise StandardError, "Not a regex file pattern: #{pattern}" if inner.nil?

  tracked.grep(Regexp.new(js_anchors_to_ruby(inner)))
end

# File patterns that name no tracked file at all.
def renovate_file_pattern_errors(file_patterns, tracked)
  file_patterns
    .reject { |pattern| renovate_matched_files(pattern, tracked).any? }
    .map { |pattern| "file pattern #{pattern} names no tracked file" }
end

# matchStrings that match none of the files their manager was given.
def renovate_match_string_errors(match_strings, files)
  contents = files.map { |path| File.read(path) }
  dead =
    match_strings.reject do |pattern|
      regexp = Regexp.new(js_anchors_to_ruby(pattern))
      contents.any? { |text| regexp.match?(text) }
    end
  dead.map do |pattern|
    "matchString #{pattern} matches nothing in #{files.join(', ')}"
  end
end

# Every way one custom manager can be quietly doing less than it says:
# a file pattern naming nothing, or a matchString matching none of the
# files that manager was given.
def renovate_manager_errors(file_patterns, match_strings, tracked)
  files = file_patterns
          .flat_map { |pattern| renovate_matched_files(pattern, tracked) }
          .uniq
  renovate_file_pattern_errors(file_patterns, tracked) +
    renovate_match_string_errors(match_strings, files)
end

desc 'Check every Renovate matchString still matches something'
task renovate_patterns_match: :no_rails do
  puts "Checking #{RENOVATE_CONFIG} patterns match real files..."
  raise StandardError, "Missing #{RENOVATE_CONFIG}" unless
    File.exist?(RENOVATE_CONFIG)

  config = File.read(RENOVATE_CONFIG)
  tracked = `git ls-files`.split("\n")
  # One custom manager today, and this reads exactly one. A second
  # would have to be read too rather than silently skipped, so say so
  # here instead of quietly checking the first and passing.
  found = config.scan(/matchStrings:\s*\[/).length
  raise StandardError, "Expected 1 matchStrings block, found #{found}" unless
    found == 1

  file_patterns = json5_string_array(config, 'managerFilePatterns')
  match_strings = json5_string_array(config, 'matchStrings')
  # An empty list passes every check below without checking anything.
  raise StandardError, "Read no patterns from #{RENOVATE_CONFIG}" if
    file_patterns.empty? || match_strings.empty?

  errors = renovate_manager_errors(file_patterns, match_strings, tracked)

  if errors.empty?
    # The counts are here so that a run which read nothing cannot look
    # like a run which found nothing wrong.
    puts "All #{file_patterns.length} file pattern(s) and " \
         "#{match_strings.length} matchString(s) match real content."
  else
    errors.each { |error| puts "ERROR: #{error}" }
    puts 'A pattern that matches nothing proposes nothing, silently.'
    puts 'Remember Renovate anchors "^" and "$" to the whole FILE.'
    exit 1
  end
end

# Only Rubies Heroku publishes for our stack will deploy, so a bumped
# .ruby-version could pass every test and fail at deploy. This asks S3
# the same question a deploy will.
#
# DYNAMIC, not static: Heroku can withdraw a Ruby under an unchanged
# tree, and the moment to hear about that is the deploy we were about
# to do. Same argument as percent_gems_up_to_date: this one still gates
# the build, though, rather than filing an issue like bundle_audit now
# does, because an undeployable Ruby is not a risk to weigh, it is a
# deploy that will not happen.
#
# NOT A MINITEST TEST. test/test_helper.rb disables outbound
# connections, and WebMock's refusal is not a network error, so any
# "skip when offline" logic would read it as an offline developer and
# skip for ever. A guard that never guards is worse than none, being
# also reassuring.
#
# Offline is a SKIP: a developer on a train is not stopped, and CI has
# a network, so CI is where this bites.
desc 'Check .ruby-version is a Ruby Heroku can deploy on our stack'
task ruby_version_deployable: :no_rails do
  require_relative '../heroku_ruby_availability'
  require_relative '../project_stack'

  version = File.read('.ruby-version').strip
  stack = ProjectStack.name
  puts "Checking Heroku has Ruby #{version} for #{stack}..."

  begin
    deployable = HerokuRubyAvailability.available?(
      version: version, stack: stack
    )
  rescue HerokuRubyAvailability::Unreachable => e
    puts "SKIPPED: #{e.message}"
    puts 'Offline, so this proves nothing either way. CI has a network.'
    next
  end

  if deployable
    puts "Heroku has ruby-#{version} for #{stack}."
  else
    puts "ERROR: Heroku has no ruby-#{version} for #{stack}."
    puts 'This would pass every test here and then fail at deploy.'
    puts "Asked for: #{HerokuRubyAvailability.url_for(
      version: version, stack: stack
    )}"
    puts 'Pick a version from .github/heroku-ruby-versions.txt, or run'
    puts '"rake heroku_ruby_versions" to see what Heroku has now.'
    exit 1
  end
end

# A convenience for humans. The weekly workflow runs the same script to
# refresh .github/heroku-ruby-versions.txt, which Renovate reads as a
# custom datasource; it lives in script/ because it must run on a bare
# runner, and our Rakefile loads config/boot, i.e. Bundler.
desc 'Print the Rubies Heroku can deploy on our stack'
task heroku_ruby_versions: :no_rails do
  sh 'script/heroku_ruby_versions'
end

# The following are invoked as needed.

desc 'Create visualization of gem dependencies (requires graphviz)'
task bundle_viz: :no_rails do
  sh 'bundle viz --version --requirements --format svg'
end

# Deploying is advancing a branch, and the two git commands that do it
# live in script/deploy rather than here.
#
# WHY NOT HERE. Rake cannot start without a COMPLETE bundle: the Rakefile
# requires config/boot.rb, which does "require 'bundler/setup'", and that
# happens before any task is chosen, so it gates :no_rails tasks too.
# Dependency updates now arrive weekly and every merged one leaves a local
# bundle incomplete until "bundle install" runs, so a deploy that lived
# here would fail exactly when somebody wanted to deploy in a hurry. The
# script is plain sh and runs in a fresh clone with no gems.
#
# These wrappers stay so "rake -T" still lists deploying and so the
# command people already type keeps working. The reasoning about
# fast-forwards, the unforced refspec, and why production waits for
# evidence moved with the code; read script/deploy.
desc 'Deploy current origin/main to staging'
task deploy_staging: :no_rails do
  sh 'script/deploy staging'
end

desc 'Deploy current origin/staging to production'
task deploy_production: :no_rails do
  sh 'script/deploy production'
end

rule '.html' => '.md' do |t|
  sh "script/my-markdown \"#{t.source}\" | script/my-patch-html > \"#{t.name}\""
end

markdown_files = Rake::FileList.new('*.md', 'docs/*.md')

# Use this task to locally generate HTML files from .md (markdown)
task 'html_from_markdown' => markdown_files.ext('.html')

file 'docs/criteria.md' =>
     [
       'criteria/criteria.yml', 'config/locales/en.yml',
       'docs/criteria-header.markdown', 'docs/criteria-footer.markdown',
       './gen_markdown.rb'
     ] do
  sh './gen_markdown.rb'
end

# Name task so we don't have to use the filename
task generate_criteria_doc: ['docs/criteria.md', :no_rails] do
end

desc 'Use fasterer to report Ruby constructs that perform poorly'
task fasterer: :no_rails do
  sh 'fasterer'
end

# Tasks for Fastly including purging and testing the cache.
namespace :fastly do
  # Implement purge_all (full purge) of Fastly CDN cache.  Invoke using:
  #   script/heroku_run HEROKU_APP_HERE rake fastly:purge_all
  # Run this if code changes will cause a change in badge level, since otherwise
  # the old badge levels will keep being displayed until the cache times out.
  # See: https://robots.thoughtbot.com/
  # a-guide-to-caching-your-rails-application-with-fastly
  # This will cause a SIGNIFICANT temporary increase in activity, since
  # it will completely empty the CDN cache.
  # This requires environment variables to be set, specifically
  # 'FASTLY_API_KEY' and 'FASTLY_SERVICE_ID'. See:
  # https://developer.fastly.com/reference/api/purging/
  # Basically, we'll do POST /service/service_id/purge_all
  # Unfortunately we *cannot* do a soft purge, "Fastly-Soft-Purge: 1"
  # on a purge-all, per the Fastly documentation.
  desc 'Purge ALL of Fastly cache (takes about 5s)'
  task purge_all: :no_rails do
    puts 'Starting purge ALL of Fastly cache (typically takes about 5s)'
    # The following is needed to load fastly_rails without bringing in the
    # entire Rails environment (which we don't need).
    $LOAD_PATH.append("#{Dir.getwd}/app/lib")
    require 'fastly_rails'
    FastlyRails.purge_all
    puts 'Cache purged'
  end

  # Purge one or more Fastly surrogate keys (e.g. after a baseline version
  # bump changes baseline badge artwork and/or criteria text -- see
  # docs/baseline_update.md and the *_SURROGATE_KEY constants in
  # app/controllers/application_controller.rb for the current key names).
  # Invoke using:
  #   script/heroku_run HEROKU_APP_HERE \
  #     bundle exec rake "fastly:purge_key[key_one,key_two]"
  # Unlike purge_all, this touches only the given key(s), leaving every
  # other cached surrogate key (including the untouched badge series)
  # intact. Same environment variable requirements as purge_all.
  desc 'Purge one or more Fastly surrogate keys (comma-separated)'
  task :purge_key, [:key] => :no_rails do |_t, args|
    keys = [args.key, *args.extras].compact
    if keys.empty?
      raise ArgumentError, 'Usage: rake "fastly:purge_key[key_one,key_two,...]"'
    end

    $LOAD_PATH.append("#{Dir.getwd}/app/lib")
    require 'fastly_rails'
    keys.each do |key|
      puts "Purging Fastly surrogate key: #{key}"
      FastlyRails.purge_by_key(key)
    end
    puts 'Done'
  end

  desc 'Test Fastly Caching'
  task :test, [:site_name] => :no_rails do |_t, args|
    args.with_defaults site_name: 'https://staging.bestpractices.dev/projects/1/badge'
    puts 'Starting test of Fastly caching'
    verbose(false) do
      sh "script/fastly_test #{args.site_name}"
    end
  end
end

desc 'Drop development database'
task drop_database: :no_rails do
  puts 'Dropping database development'
  # Command from http://stackoverflow.com/a/13245265/1935918
  sh "echo 'SELECT pg_terminate_backend(pg_stat_activity.pid) FROM " \
     'pg_stat_activity WHERE datname = current_database() AND ' \
     "pg_stat_activity.pid <> pg_backend_pid();' | psql development; " \
     'dropdb -e development'
end

desc 'Copy database from production into development (requires access privs)'
task pull_production: :no_rails do
  puts 'Getting production database'
  # Uses a Heroku backup (captured fresh here), downloaded over HTTPS and
  # restored locally, rather than "heroku pg:pull" (a live pg_dump
  # streamed over a raw TCP connection straight to the database on port
  # 5432). That direct approach is unreliable from some networks: e.g. a
  # VM's virtual NAT can block or mishandle port 5432 specifically while
  # HTTPS works fine. Backups go over HTTPS end to end, so this works
  # regardless of what's between here and Heroku's database host.
  #
  # Restore into an EMPTY database (db:create, not db:setup) rather than
  # one already carrying our current schema. If local migrations are
  # ahead of production (e.g. a new table with a foreign key into
  # "users"), pg_restore --clean only knows how to drop what's in the
  # dump's own table of contents; it can't see that local-only
  # dependent object, so dropping "users" to make way for the restored
  # copy fails, which then cascades into missing-row foreign key errors
  # later in the restore. Restoring into an empty database sidesteps
  # this: pg_restore builds the schema fresh from the dump, so there's
  # nothing to clean up first. db:migrate afterward brings that
  # production-shaped schema forward to match local migrations.
  sh 'heroku pg:backups:capture --app production-bestpractices && ' \
     'curl -fo db/latest.dump `heroku pg:backups:url ' \
     '     --app production-bestpractices` && ' \
     'rake drop_database && rake db:create && ' \
     'pg_restore --verbose --no-acl --no-owner -U `whoami` ' \
     '           -d development db/latest.dump && ' \
     'rake db:migrate'
end

# Copy the most recent backup of production to staging.
# This way we don't disturb production unnecessarily.
# If you want the current active database, you can # force a backup with:
# heroku pg:backups:capture --app production-bestpractices
# NOTE: deploying to staging no longer calls this.  The CircleCI deploy
# job does the same refresh itself, under maintenance mode, whenever the
# branch is exactly "staging".  This task remains for refreshing staging
# out of band, without a deploy. Watch to ensure it worked with no errors.
desc 'Copy production database backup to staging (not part of deploying)'
task production_to_staging: :no_rails do
  sh 'heroku pg:backups:restore $(heroku pg:backups:url ' \
     '--app production-bestpractices) DATABASE_URL ' \
     '--app staging-bestpractices --confirm staging-bestpractices'
  sh 'script/heroku_run staging-bestpractices ' \
     'bundle exec rake db:migrate'
end

# TRUSTED_PROXIES is a static fallback for Fastly's public IP list, used
# only if fetching TRUSTED_PROXIES_URL fails at boot. Fastly adds ranges
# now and then, and the app logs "TRUSTED_PROXIES (static) is OUT OF
# DATE" when the two differ. These tasks run on your machine and use the
# heroku CLI.
FASTLY_IP_LIST_URL = 'https://api.fastly.com/public-ip-list'
HEROKU_APPS = %w[staging-bestpractices production-bestpractices].freeze

# @return [Array<String>] Fastly's current IP ranges (IPv4 and IPv6)
def fastly_public_ips
  require 'net/http'
  require 'json'
  response = Net::HTTP.get_response(URI(FASTLY_IP_LIST_URL))
  response.value # Raise unless 2xx
  json = JSON.parse(response.body)
  (json['addresses'] + json['ipv6_addresses']).sort
end

# @return [Array<String>] app's TRUSTED_PROXIES value, as a list
def heroku_trusted_proxies(app)
  IO.popen(['heroku', 'config:get', 'TRUSTED_PROXIES', '--app', app], &:read)
    .split(',').map(&:strip).reject(&:empty?)
end

desc 'Compare Heroku apps\' TRUSTED_PROXIES with Fastly\'s IP list'
task :trusted_proxies_check, [:app] => :no_rails do |_t, args|
  live = fastly_public_ips
  (args[:app] ? [args[:app]] : HEROKU_APPS).each do |app|
    static = heroku_trusted_proxies(app)
    missing = live - static
    extra = static - live
    puts "#{app}: #{missing.empty? && extra.empty? ? 'up to date' : 'OUT OF DATE'}"
    missing.each { |ip| puts "  missing (in Fastly's list): #{ip}" }
    extra.each { |ip| puts "  extra (not in Fastly's list): #{ip}" }
  end
end

desc 'Set a Heroku app\'s TRUSTED_PROXIES to Fastly\'s IP list (restarts it)'
task :trusted_proxies_update, [:app] => :no_rails do |_t, args|
  app = args[:app] or abort 'Usage: rake "trusted_proxies_update[APP]"'
  sh 'heroku', 'config:set', '--app', app,
     "TRUSTED_PROXIES=#{fastly_public_ips.join(',')}"
end

# require 'rails/testtask.rb'
# Rails::TestTask.new('test:features' => 'test:prepare') do |t|
#   t.pattern = 'test/features/**/*_test.rb'
# end

task 'test:features' => ['test:prepare', :no_rails] do
  $LOAD_PATH << 'test'
  Minitest.rake_run(['test/features'])
end

# This gem isn't available in production
# Use string comparison, because Rubocop doesn't know about fake_production
#
# Read the environment from ENV rather than from Rails.env, because this
# runs at FILE SCOPE: it decides which task to define, so it executes
# when the Rakefile loads this file, which is before Rails exists. That
# is not a loss of fidelity; Rails.env is itself
# ENV['RAILS_ENV'] || ENV['RACK_ENV'] || 'development'.
rails_env = ENV['RAILS_ENV'] || ENV['RACK_ENV'] || 'development'
if %w[production fake_production].include?(rails_env)
  task :eslint do
    puts 'Skipping eslint checking in production (libraries not available).'
  end
else
  require 'eslintrb/eslinttask'
  Eslintrb::EslintTask.new :eslint do |t|
    t.pattern = 'app/assets/javascripts/*.js'
    # If you modify the exclude_pattern, also modify file .eslintignore
    t.exclude_pattern = 'app/assets/javascripts/application.js'
    # The configuration is in .eslintrc
    t.options = :eslintrc
  end
end
# Marked here rather than at the definition, because the definition
# belongs to the eslintrb gem: it builds the task for us, so there is no
# "task :eslint" line of ours to annotate. Linting JavaScript needs no
# Rails either way.
#
# This does not race the definition, which is the obvious worry.
# Eslintrb::EslintTask.new defines the task inside new: it yields self so
# the block can configure it, then calls define. So :eslint exists by the
# time we get here, from whichever branch above ran. Verified in both
# RAILS_ENV values, and the audit in the Rakefile would refuse to run at
# all if this line ever stopped taking effect.
#
# Note the string. Rake's task DSL converts prerequisites to strings, but
# Task#enhance stores whatever it is given, so :no_rails as a symbol
# would not match and the audit would report this task as unanswered.
Rake::Task[:eslint].enhance(['no_rails'])

desc 'Run in fake_production mode'
# This tests the asset pipeline
task fake_production: :no_rails do
  sh 'RAILS_ENV=fake_production bundle exec rake assets:precompile'
  sh 'RAILS_ENV=fake_production bundle check || bundle install'
  sh 'RAILS_ENV=fake_production rails server -p 4000'
end

desc 'precompile assets'
task precompile: :no_rails do
  sh 'rm -rf tmp/cache/* public/assets/*'
  sh 'bundle exec rake assets:precompile'
end

# rubocop:disable-next Metrics/MethodLength
def normalize_values(input, locale)
  # The destination locale is "locale".
  input.transform_values! do |value|
    if value.is_a?(Hash)
      normalize_values value, locale
    elsif value.is_a?(String)
      normalize_string value, locale
    elsif value.is_a?(NilClass)
      value
    else
      raise TypeError 'Not Hash, String or NilClass'
    end
  end
end

# rubocop:disable-next Metrics/MethodLength
def normalize_string(value, locale)
  # Remove trailing whitespace
  value.sub!(/\s+$/, '')
  # Forcibly substitute GitHub organization with literal string match
  value = value.gsub('github.com/coreinfrastructure/best-practices-badge',
                     'github.com/ossf/best-practices-badge')

  # Forcibly substitute the old production domain with the current one.
  # Our site moved from bestpractices.coreinfrastructure.org to
  # www.bestpractices.dev (we use the www. host, not the bare domain,
  # because bare DNS domains complicate our Fastly CDN setup). Like the
  # GitHub-org rewrite above, this catches stale references that arrive
  # via translation.io so we don't have to hand-edit translated strings.
  value = value.gsub('bestpractices.coreinfrastructure.org',
                     'www.bestpractices.dev')

  return value if value.exclude?('<')

  # Google Translate generates html text that has predictable errors.
  # The last entry mitigates the target=... vulnerability.  We don't need
  # to "counter" attacks from ourselves, but it does no harm and it's
  # easier to protect against everything.
  value.gsub('< a ', '<a ')
       .gsub(/< \057/, '</')
       .gsub(/<\057 /, '</')
       .gsub('<Strong>', '<strong>')
       .gsub('<Em>', '<em>')
       .gsub(/ Href *=/, 'href=')
       .gsub('href = ', 'href=')
       .gsub('class = ', 'class=')
       .gsub('target = ', 'target=')
       .gsub('target="_ blank">', 'target="_blank">')
       .gsub(/target="_blank" *>/, 'target="_blank" rel="noopener">')
       .gsub(%r{https: // }, 'https://')
       .gsub(%r{href="/en/}, "href=\"/#{locale}/")
       .gsub(%r{href='/en/}, "href='/#{locale}/")
end

def normalize_yaml(path)
  # Reformats with a line-width of 80, removes trailing whitespace from all
  # values and fixes some predictable errors automatically.
  require 'yaml'
  Dir[path].each do |filename|
    # Compute locale from filename (it must be before the last period)
    locale = filename.split('.')[-2]
    normalized = normalize_values(YAML.load_file(filename), locale)
    File.write(filename, normalized.to_yaml(line_width: 60).gsub(/\s+$/, ''))
  end
end

desc "Ensure you're on the main branch"
task ensure_main: :no_rails do
  raise StandardError, 'Must be on main branch to proceed' unless
    `git rev-parse --abbrev-ref HEAD` == "main\n"

  puts 'On main branch, proceeding...'
end

desc 'Reformat en.yml'
task reformat_en: :environment do
  normalize_yaml Rails.root.join('config', 'locales', 'en.yml')
end

desc 'Fix locale text'
task fix_localizations: :environment do
  normalize_yaml Rails.root.join('config', 'locales', 'translation.*.yml')
end

desc 'Save English translation file as .ORIG file'
task backup_en: :environment do
  FileUtils.cp Rails.root.join('config', 'locales', 'en.yml'),
               Rails.root.join('config', 'locales', 'en.yml.ORIG'),
               preserve: true # this is the equivalent of cp -p
end

desc 'Restore English translation file from .ORIG file'
task restore_en: :environment do
  FileUtils.mv Rails.root.join('config', 'locales', 'en.yml.ORIG'),
               Rails.root.join('config', 'locales', 'en.yml')
end

# The "translation:sync" task syncs up the translations, but uses the usual
# YAML writer, which writes out trailing whitespace.  It should not do that,
# and the trailing whitespace causes later failures in testing, so we fix.
# Problem already reported:
# - https://github.com/aurels/translation-gem/issues/13
# - https://github.com/yaml/libyaml/issues/46
# We save and restore the en version around the sync to resolve.
# The task only runs in development, since the gem is only loaded then.
#
# This enhances a task the translation.io GEM defines, so it can only run
# once that gem's tasks exist, which is after Rails boots. Registered
# through after_rails_tasks (see the Rakefile) rather than run here: at
# file scope "Rake::Task['translation:sync']" would raise, and guarding
# it with task_defined? would be worse, because the enhancement would
# silently stop happening rather than failing.
after_rails_tasks do
  if Rails.env.development?
    Rake::Task['translation:sync'].enhance %w[ensure_main backup_en] do
      at_exit do
        Rake::Task['restore_en'].invoke
        Rake::Task['fix_localizations'].invoke
        puts "Now run: git commit -sam 'rake translation:sync'"
      end
    end
  end
end

desc 'Fix Gravatar use_gravatar fields for local users'
task fix_use_gravatar: :environment do
  User.where(provider: 'local').find_each do |u|
    actually_exists = u.gravatar_exists
    if u.use_gravatar != actually_exists # Changed result - set and store
      # Use "update_column" so that updated_at isn't changed, and also
      # to do things more quickly.  There are no model validations that
      # can be affected setting this boolean value, so let's skip them.
      # rubocop: disable-next Rails/SkipsModelValidations
      u.update_column(:use_gravatar, actually_exists)
    end
  end
end

require 'net/http'
# Request uri, reply true if fetchable. Follow redirects 'limit' times.
# See: https://docs.ruby-lang.org/en/2.0.0/Net/HTTP.html
# rubocop:disable-next Metrics/MethodLength
def fetchable?(uri_str, limit = 10)
  return false if limit <= 0

  # Use GET, not HEAD. Some websites will say a page doesn't exist when given
  # a HEAD request, yet will redirect correctly on a GET request. Ugh.
  response = Net::HTTP.get_response(URI.parse(uri_str))
  case response
  when Net::HTTPSuccess then
    return true
  when Net::HTTPRedirection then
    # Recurse, because redirection might be to a different site
    location = response['location']
    warn "    redirected to <#{location}>"
    return fetchable?(location, limit - 1)
  else
    return false
  end
end

def link_okay?(link)
  return false if link.blank?
  # '%{..}' is used when we generate URLs, presume they're okay.
  return true if link.start_with?('mailto:', '/', '#', '%{')
  # Shortcut: If we have anything other than http/https, it's wrong.
  return false unless link.start_with?('https://', 'http://')
  # Quick check - if there's a character other than URI-permitted, fail.
  # Note that space isn't included (including space is a common error).
  return false if %r{[^-A-Za-z0-9_\.~!*'\(\);:@\&=+\$,\/\?#\[\]%]}.match?(link)

  warn "  <#{link}>"
  fetchable?(link)
end

def validate_links_in_string(translation, from, seen)
  translation.scan(/href=["'][^"']+["']/).each do |snippet|
    link = snippet[6..-2]
    next if seen.include?(link) # Already seen it, don't complain again.

    if link_okay?(link)
      seen.add(link)
    else
      # Don't add failures to what we've seen, so that we report all failures
      puts "\nFAILED LINK IN #{from.join('.')} : <#{link}>"
    end
  end
end

# Recursive validate links.  "seen" refers to a set of links already seen.
# To recurse we really want kind_of?, not is_a?, so disable rubocop rule
# rubocop:disable-next Style/ClassCheck
def validate_links(translation, from, seen)
  if translation.kind_of?(Array)
    translation.each_with_index do |i, part|
      validate_links(part, from + [i], seen)
    end
  elsif translation.kind_of?(Hash)
    translation.each { |key, part| validate_links(part, from + [key], seen) }
  elsif translation.kind_of?(String) # includes safe_html
    validate_links_in_string(translation.to_s, from, seen)
  end
end

desc 'Validate hypertext links'
task validate_hypertext_links: :environment do
  seen = Set.new # Track what we've already seen (we'll skip them)
  I18n.available_locales.each do |loc|
    validate_links I18n.t('.', locale: loc), [loc], seen
  end
end

# Convert project.json -> project.sql (a command to re-insert data).
# This only *generates* a SQL command; I did it this way so that it's easy
# to check the command to be run *before* executing it, and this also makes
# it easy to separately determine the database to apply the command to.
# Note that this depends on non-standard PostgreSQL extensions.
desc 'Convert file "project.json" into SQL insertion command in "project.sql".'
task create_project_insertion_command: :no_rails do
  puts 'Reading file project.json (this uses PostgreSQL extensions)'
  file_contents = File.read('project.json')
  data_hash = JSON.parse(file_contents)
  project_id = data_hash['id']
  puts "Inserting project id #{project_id}"
  # Escape JSON using SQL escape ' -> '', so we can use it in a SQL command
  escaped_json = "'" + file_contents.gsub("'", "''") + "'"
  sql_command = 'insert into projects select * from ' + "json_populate_record(NULL::projects, #{escaped_json});"
  File.write('project.sql', sql_command)
  puts 'File project.sql created. To use this, do the following (examples):'
  puts 'Local:  rails db < project.sql'
  puts 'Remote: heroku pg:psql --app production-bestpractices < project.sql'
end

# Change owner of PROJECT to USER. Both must be numbers. To use:
# script/heroku_run production-bestpractices rake change_owner -- PROJECT OWNER
# You can run a SQL command to do this instead, but an error such as
# forgetting the WHERE clause can cause a big mistake. The statement would be:
# echo "UPDATE projects SET user_id = {OWNER_NUM} WHERE id = {PROJECT_NUM}" | \
#  heroku pg:psql --app production-bestpractices

desc 'Change owner of PROJECT. rake change_owner -- PROJECT_NUM NEW_OWNER_NUM'
task change_owner: :environment do
  # Project.update_all_badge_percentages(Criteria.keys)
  ARGV.shift # Drop rake task name
  ARGV.shift # Drop '--'
  project_number = Integer(ARGV.first) # Raise exceptions on non-integers
  user_number = Integer(ARGV[1])
  # Retrieve and print current project/owner
  project = Project.find(project_number.to_i)
  puts("Project      ##{project.id} #{project.name}")
  old_owner_id = project.user_id
  old_owner_name = User.find_by(id: old_owner_id)&.name
  puts("Former owner ##{old_owner_id} #{old_owner_name}")
  # Retrieve and print new owner info
  new_owner_id = user_number.to_i
  new_owner_record = User.find(new_owner_id)
  new_owner_name = new_owner_record.name
  puts("New owner    ##{new_owner_id} #{new_owner_name}")
  # Cause change
  if project.user_id == new_owner_id
    puts('No change, nothing done')
  else
    project.user_id = new_owner_id
    project.save!
    puts("Revert with: rake change_owner -- #{project.id} #{old_owner_id}")
  end
  # Rake tries to run the arguments which is annoying.
  # ARGV.shift; ARGV.shift doesn't work, so just flat-out exit(0).
  exit(0)
end

# Use this if the badge rules change.  This will email those who
# lose a badge because of the changes (gains are not emailed here).
desc 'Run to recalculate all badge percentages for all projects'
task update_all_badge_percentages: :environment do
  Project.update_all_badge_percentages(Criteria.keys)
end

desc 'Run to recalculate higher-level badge percentages for all projects'
task update_all_higher_level_badge_percentages: :environment do
  Project.update_all_badge_percentages(Criteria.keys - ['0'])
end

# Recalculate ONLY the baseline badge percentages for all projects, and queue
# badge-loss notifications for owners who fall below a baseline level.
# This is the deferred, non-transactional replacement for migration
# 20260607150000 (see that migration's comment): the OSPS baseline was bumped
# from v2025.10.10 to v2026.02.19 (#2726), adding criteria, so projects that
# earned a baseline badge under the old version no longer qualify. Run this
# only after those owners have been warned and given a grace period.
# Scoped to the baseline levels so it does not disturb the metal badges.
desc 'Recalculate baseline badge percentages and notify baseline losses'
task recalc_baseline_and_notify_losses: :environment do
  Project.update_all_badge_percentages(Sections::BASELINE_LEVEL_NAMES)
end

# Set baseline badge-loss warning flags for every project that will fall below
# a baseline level, effective on EFFECTIVE_DATE, so the reminders task can
# email the owners in advance. This is the baseline-scoped companion of
# recalc_baseline_and_notify_losses: warn first, then recalc on or after the
# effective date. It reads EFFECTIVE_DATE like its whole-badge sibling
# update_badge_warnings, but requires strict YYYY-MM-DD form. Example:
#   rake update_baseline_badge_warnings EFFECTIVE_DATE=2026-07-31
desc 'Set baseline badge-loss warnings; EFFECTIVE_DATE=YYYY-MM-DD required'
task update_baseline_badge_warnings: :environment do
  date_str =
    ENV.fetch('EFFECTIVE_DATE') do
      raise ArgumentError, 'Set EFFECTIVE_DATE=YYYY-MM-DD, e.g. 2026-07-31'
    end
  unless date_str.match?(/\A\d{4}-\d{2}-\d{2}\z/)
    raise ArgumentError, 'EFFECTIVE_DATE must be YYYY-MM-DD, e.g. 2026-07-31'
  end

  # strptime also rejects impossible dates such as 2026-13-40.
  Project.update_all_badge_warnings(
    Sections::BASELINE_LEVEL_NAMES,
    effective_date: Date.strptime(date_str, '%Y-%m-%d')
  )
end

desc 'Backfill baseline_tiered_percentage for all projects'
task backfill_baseline_tiered_percentage: :environment do
  puts 'Backfilling baseline_tiered_percentage for all projects...'
  count = 0
  # Small batch: projects are very wide (>400 cols), so the default 1000 can
  # OOM a 512MB dyno. See Project::BULK_RECALC_BATCH_SIZE.
  Project.find_each(batch_size: Project::BULK_RECALC_BATCH_SIZE) do |project|
    # rubocop:disable Rails/SkipsModelValidations
    # Intentionally skip validations for performance; we're computing from existing data
    project.update_column(:baseline_tiered_percentage,
                          project.compute_baseline_tiered_percentage)
    # rubocop:enable Rails/SkipsModelValidations
    count += 1
    puts "Processed #{count} projects..." if (count % 1000).zero?
  end
  puts "Done. Updated #{count} projects."
end

# Rekeys all stored user email addresses after an EMAIL_ENCRYPTION_KEY rotation.
# See docs/secrets-policy.md for the full rotation procedure (including
# how to use BADGEAPP_DENY_LOGIN to quiesce the database first).
# Safe to re-run if interrupted. Fails if any user could not be rekeyed,
# so the old keys are not removed while some addresses still need them.
desc 'Rekey (change keys) of email addresses'
task rekey: :environment do
  old_key = [ENV.fetch('EMAIL_ENCRYPTION_KEY_OLD', nil)].pack('H*')
  old_salt_hex = ENV.fetch('EMAIL_BLIND_INDEX_KEY_OLD', nil).presence
  old_salt =
    if old_salt_hex
      [old_salt_hex].pack('H*')
    else
      ActiveRecord::Encryption.config.key_derivation_salt
    end
  failed_ids = User.rekey_all(old_key, old_salt)
  next if failed_ids.empty?

  abort(
    "Could not rekey #{failed_ids.size} user(s): #{failed_ids.join(', ')}. " \
    'Keep EMAIL_ENCRYPTION_KEY_OLD and EMAIL_BLIND_INDEX_KEY_OLD set.'
  )
end

# Copies legacy-format email addresses into the Active Record Encryption
# columns. The migration does this for every existing user; run this once
# after that deploy completes, to copy users the previous release created
# while the migration was running. Safe to re-run: users that already have
# a new-format email address are skipped.
desc 'Copy legacy-format email addresses into the new encrypted columns'
task copy_legacy_emails: :environment do
  require Rails.root.join(
    'db', 'migrate',
    '20261101170000_migrate_attr_encrypted_to_rails_encryption.rb'
  )
  copied = MigrateAttrEncryptedToRailsEncryption.new.copy_legacy_emails
  puts "Copied #{copied} legacy-format email address(es)."
end

# "test:run" belongs to Rails, so this can only run once Rails has
# defined it. See the Rakefile for after_rails_tasks.
after_rails_tasks do
  Rake::Task['test:run'].enhance ['test:features']
end

# Ensure assets are precompiled before running any test task.
# Outside CI: auto-recompiles if stale (avoids hours of debugging cache bugs).
# In CI: fails fast to catch missing precompilation in the pipeline.
# NOTE: Added as a test-task prereq rather than in an initializer,
# to avoid the startup-time interference described in
# lib/asset_staleness_middleware.rb (e.g., assets:precompile itself
# starts with stale assets — checking at startup would spuriously fail it).
%w[test test:all test:system].each do |t|
  Rake::Task[t].enhance(['test:ensure_assets']) if Rake::Task.task_defined?(t)
end

desc 'Ensure a database and current precompiled assets before running tests'
task 'test:ensure_assets' => :environment do
  # Here because this runs before anything that prepares the test database.
  require_relative '../../test/test_postgres'
  TestPostgres.ensure_available

  # require_relative path from lib/tasks/ up to project root then into lib/
  require_relative '../../lib/asset_staleness_checker'
  checker = AssetStalenessChecker.from_rails_config(Rails.application)
  next unless checker&.assets_stale?

  if ENV['CI']
    abort 'ERROR: Stale precompiled assets detected. Run: rake assets:precompile'
  else
    warn 'WARNING: Stale assets detected, auto-recompiling...'
    Rake::Task['assets:precompile'].invoke
  end
end

# Clear test coverage results to start fresh.
# SimpleCov merges results from previous runs, which can be misleading
# if there's "old" information present.
desc 'Clear all previous test coverage results'
task 'test:clear' => :environment do
  puts 'test:clear - Clearing all previous test coverage results.'

  # Remove the entire directory to ensure a 100% fresh start
  # with no previous results. It will be recreated later.
  coverage_dir = Rails.root.join('coverage')
  FileUtils.rm_rf(coverage_dir)
end

# Run all tests with parallelization for regular tests.
# System tests run separately (serial) due to the heavy load they impose.
# SimpleCov automatically merges coverage from all parallel workers.
# Clears coverage first to avoid merging stale results from previous runs.
desc 'Run ALL tests: regular tests parallelized, system tests serial'
task 'test:optimized' => ['test:ensure_assets', :no_rails] do
  puts 'To see test names, set env var SLOW=true' if ENV['SLOW'].to_s.empty?

  require 'simplecov'
  # Clear all previous test results FIRST so we have clean results
  Rake::Task['test:clear'].invoke
  # Set an ENV var so SimpleCov knows not to format the report yet
  ENV['DEFER_COVERAGE'] = 'true'
  # Prepare the test database
  Rake::Task['test:prepare'].invoke

  # Run "normal" tests and report their intermediate results
  sh 'rails test'
  # result.covered_percent calculates based on what's in the
  # .resultset.json right now, WITHOUT indicating that we're done testing
  intermediate_total = SimpleCov.result.covered_percent.round(2)
  puts "\nIntermediate Coverage (Regular Tests): #{intermediate_total}%\n"

  # Keep its coverage separate from the regular tests'; see .simplecov
  sh({ 'COVERAGE_JOB' => 'system' }, 'rails test:system')
  # Report any coverage gaps
  Rake::Task['test:coverage_gaps'].invoke
end

desc 'Report coverage gaps from SimpleCov results'
task 'test:coverage_gaps' => :environment do
  require 'simplecov'

  puts 'Merging results from all runs...'
  # It returns a SimpleCov::Result object.
  result = SimpleCov::ResultMerger.merged_result

  puts "Combined Coverage: #{result.covered_percent.round(2)}%"

  # In CI, write coverage/coverage.json from the merged result so the
  # Codecov CLI (see .circleci/config.yml) has a file to upload. This MUST
  # happen here, not in test_helper.rb: the test workers run with
  # DEFER_COVERAGE set, which swaps in the minimal SimpleFormatter, so a
  # report formatter never runs during the test processes. The merged
  # result is only complete once all parallel + system test runs finish.
  #
  # We use SimpleCov::Formatter::JSONFormatter (from simplecov_json_formatter,
  # a dependency of simplecov) because Codecov's backend natively parses its
  # output. We previously used the abandoned 'codecov' gem's formatter, but
  # it emits the deprecated "network" report format that the current Codecov
  # backend rejects as "unusable report ... incorrect data format", silently
  # yielding 0% coverage on the site even though the upload itself succeeds.
  if ENV['CI']
    require 'simplecov_json_formatter'
    SimpleCov::Formatter::JSONFormatter.new.format(result)
  end

  # Iterate through files using SimpleCov's own 'missed_lines' logic
  # to report what we missed.
  gaps_found = false
  result.files.each do |source_file|
    missed_lines = source_file.missed_lines.map(&:line_number)

    next if missed_lines.empty?

    # We have missed lines. Group consecutive lines into ranges.
    ranges = []
    missed_lines.sort.each do |line|
      if ranges.empty? || ranges.last.last != line - 1
        ranges << [line, line]
      else
        ranges.last[1] = line
      end
    end

    range_strs = ranges.map { |f, l| f == l ? f.to_s : "#{f}-#{l}" }
    relative_path = source_file.filename.sub("#{Rails.root}/", '')
    puts 'FAILURE: Untested production code statements exist.' unless gaps_found
    puts 'Untested lines (FILENAME: LINE NUMBERS) are:' unless gaps_found
    puts "#{relative_path}: #{range_strs.join(', ')}"
    gaps_found = true
  end

  puts 'All files have 100% statement coverage.' unless gaps_found
  raise StandardError, 'Has untested production code statements.' if gaps_found
end

# See docs/github-edit-rights.md. To recheck one project (even if it already
# has an ID), e.g., project 1234: rake 'fill_github_account_ids[1234]'
desc 'Record the GitHub account IDs of projects that have none (takes hours)'
task :fill_github_account_ids, [:project_id] => :environment do |_task, args|
  Project.fill_github_account_ids(id: args[:project_id]) do |project, new_id|
    puts "#{project.id} #{project.repo_url}: " \
         "#{project.repo_github_account_id.inspect} -> #{new_id || 'no answer, unchanged'}"
  end
end

# See docs/github-edit-rights.md. Shows how the fill is going.
desc 'Count projects lacking a GitHub account ID, show the latest fill job'
task github_account_ids_status: :environment do
  puts "#{Project.lacking_github_account_id.count} GitHub repo URLs have " \
       'no recorded GitHub account ID.'
  job = FillGithubAccountIdsJob.latest
  if job
    puts "Latest fill job: #{job.status || 'unknown'}, " \
         "resumed #{job.arguments['resumptions'] || 0} times, created #{job.created_at}"
  else
    puts 'Latest fill job: none'
  end
end

# List purgeable users (never-activated local accounts older than
# UNACTIVATED_ACCOUNT_LIFETIME that have no project or additional rights)
# to stdout as CSV, one per line: name, email, created_at.
# Requires EMAIL_ENCRYPTION_KEY and EMAIL_BLIND_INDEX_KEY to decrypt emails.
# Example: EMAIL_ENCRYPTION_KEY=... EMAIL_BLIND_INDEX_KEY=... rake list_purgeable_unactivated_users
desc 'Print purgeable never-activated local accounts to stdout as CSV.'
task list_purgeable_unactivated_users: :environment do
  require 'csv'
  csv = CSV.new($stdout)
  csv << %w[name email created_at]
  User.purgeable_unactivated_accounts.find_each do |user|
    csv << [user.name, user.email_if_decryptable, user.created_at.iso8601]
  end
end

# Identify activated local accounts that look like bot/spam registrations.
# Used by list_suspicious_activated_users and purge_suspicious_activated_users.
# Each yields/lists only accounts that:
#   - are local (password-based), activated, own no projects, have no
#     additional_rights, have not logged in for over a year (or never), and
#     were created more than a year ago.
#
# Heuristics (reasons) reported per account:
#
#   random_email   - the local part has 4+ dot-separated segments of 1-3 chars,
#                    matching the fragmented pattern bots use to register many
#                    accounts from one Gmail address (Gmail ignores dots in the
#                    local part, so a.b.c.d@gmail.com and abcd@gmail.com
#                    deliver to the same inbox). Note: some privacy-conscious
#                    users deliberately dot their own address as a
#                    spam-tracking alias per service, but such users typically
#                    log in and own projects (both filtered out above).
#
# The following name heuristics apply only to Latin-script names (names
# containing characters outside U+0000-U+024F are skipped — they may be
# Chinese, Arabic, Cyrillic, etc. and require different analysis):
#
#   low_vowels     - fewer than 15% of letters are vowels (aeiou/y plus common
#                    accented Latin vowels). All human languages use vowels;
#                    a very low ratio strongly suggests a random string.
#
#   consonant_run  - 5 or more consecutive consonants within a single word.
#                    Even the most consonant-heavy natural languages rarely
#                    exceed 4 in a row.
#
#   rare_letters   - more than 35% of inner-word letters (excluding capitalised
#                    first letters, which are conventional in proper names) are
#                    from {q, x, z, j} — uncommon in nearly all Latin-script
#                    languages.
#

# Yields each suspicious activated user with their decrypted email and reasons.
# rubocop:disable-next Metrics/MethodLength
def each_suspicious_activated_user
  one_year_ago = 1.year.ago
  User.where(provider: 'local', activated: true)
      .where('last_login_at < ? OR last_login_at IS NULL', one_year_ago)
      .where(created_at: ...one_year_ago)
      .where.missing(:projects)
      .where.missing(:additional_rights)
      .find_each do |user|
    email = user.email_if_decryptable
    reasons = SuspiciousUserUtils.name_suspicion_reasons(user.name.to_s)
    reasons << 'random_email' if SuspiciousUserUtils.suspicious_email?(email)
    next if reasons.empty?

    yield user, email, reasons
  end
end

desc 'Print suspicious activated local accounts to stdout as CSV.'
task list_suspicious_activated_users: :environment do
  require 'csv'
  csv = CSV.new($stdout)
  csv << %w[name email created_at last_login_at reasons]
  each_suspicious_activated_user do |user, email, reasons|
    csv << [
      user.name, email, user.created_at.iso8601,
      user.last_login_at&.iso8601, reasons.join(';')
    ]
  end
end

desc 'Destroy suspicious activated local accounts (see list_suspicious_activated_users).'
task purge_suspicious_activated_users: :environment do
  count = 0
  each_suspicious_activated_user do |user, _email, _reasons|
    user.destroy
    count += 1
  end
  puts "Purged #{count} suspicious activated account(s)."
end

# Run this task to email a limited set of reminders to inactive projects
# and to drain any pending badge-loss or badge-warning notification queues.
# Configure your system (e.g., Heroku) to run this daily.  If you're using
# Heroku, see: https://devcenter.heroku.com/articles/scheduler
# rubocop:disable Style/Send
desc 'Send daily reminder and badge-notification emails (rate-limited).'
task reminders: :environment do
  puts 'Sending inactive project reminders. List of reminded project ids:'
  p ProjectsController.send :send_reminders
  puts 'Sending badge-loss notifications. Emails sent:'
  p Project.send_loss_notifications
  puts 'Sending badge-warning notifications. Emails sent:'
  p Project.send_warning_notifications
  puts 'Sending broken-link notifications. Emails sent:'
  p Project.send_broken_link_notifications
  true
end
# rubocop:enable Style/Send

# Send badge-loss notifications as a standalone task.
# Normally this is called automatically by the 'reminders' task.
# Only notifies owners whose badge was lost due to criteria changes
# (set by update_all_badge_percentages). Respects user important_notifications
# preference and caps at BADGEAPP_MAX_BADGE_LOSS_NOTIFICATIONS (default 10).
desc 'Send badge-loss notifications (rate-limited); also runs via reminders.'
task badge_loss_notifications: :environment do
  puts 'Sending badge-loss notifications. Emails sent:'
  p Project.send_loss_notifications
  true
end

# Run this task to preview which projects would lose a badge when criteria
# change.  No database writes are made; results are printed to stdout.
# Provide the date the criteria change takes effect via EFFECTIVE_DATE.
# Example: rake badge_warning_report EFFECTIVE_DATE=2026-05-01
desc 'Print projects that would lose a badge when criteria change (no DB writes).'
task badge_warning_report: :environment do
  date_str =
    ENV.fetch('EFFECTIVE_DATE') do
      raise ArgumentError, 'Set EFFECTIVE_DATE=YYYY-MM-DD'
    end
  Project.update_all_badge_warnings(
    Criteria.keys, effective_date: Date.parse(date_str), report: true
  )
end

# Run this task once after reviewing badge_warning_report to set the warning
# flags so that badge_warning_notifications can send emails.
# Example: rake update_badge_warnings EFFECTIVE_DATE=2026-05-01
desc 'Set badge-warning flags for projects that will lose a badge.'
task update_badge_warnings: :environment do
  date_str =
    ENV.fetch('EFFECTIVE_DATE') do
      raise ArgumentError, 'Set EFFECTIVE_DATE=YYYY-MM-DD'
    end
  Project.update_all_badge_warnings(
    Criteria.keys, effective_date: Date.parse(date_str)
  )
end

# Send badge-warning notifications as a standalone task.
# Normally this is called automatically by the 'reminders' task.
# Only notifies owners whose badge WILL BE lost due to upcoming criteria
# changes (set by update_badge_warnings). Respects user important_notifications
# preference and caps at BADGEAPP_MAX_BADGE_WARNING_NOTIFICATIONS (default 10).
desc 'Send badge-warning notifications (rate-limited); also runs via reminders.'
task badge_warning_notifications: :environment do
  puts 'Sending badge-warning notifications. Emails sent:'
  p Project.send_warning_notifications
  true
end

desc 'Send pending broken-link notifications (rate-limited); also runs via reminders.'
task broken_link_notifications: :environment do
  puts 'Sending broken-link notifications. Emails sent:'
  p Project.send_broken_link_notifications
  true
end

# See docs/broken_link_checking_plan.md.
desc 'Check project links; run daily (the "daily" task runs it).'
task check_broken_links: :environment do
  puts 'Checking project links. Summary:'
  p Project.check_projects_links
  true
end

# script/fix_broken_links runs this on Heroku. EDITS is the URL-safe Base64
# encoding of {"project": ID, "edits": [[field, old, new], ...]}; see
# replace_links!. We encode it because it goes through several shells.
desc "Replace links in a project's justifications or its homepage_url (for script/fix_broken_links)."
task replace_links: :environment do
  request = JSON.parse(Base64.urlsafe_decode64(ENV.fetch('EDITS')))
  puts Project.replace_links(request['project'], request['edits'])
end

# rubocop:disable Style/Send
desc 'Send monthly announcement of passing projects'
task monthly_announcement: :environment do
  puts 'Sending monthly announcement. List of reminded project ids:'
  p ProjectsController.send :send_monthly_announcement
  true
end
# rubocop:enable Style/Send

desc 'Run monthly tasks (called from "daily")'
task monthly: %i[environment monthly_announcement fix_use_gravatar] do
end

# Send a mass email, subject MASS_EMAIL_SUBJECT, body MASS_EMAIL_BODY.
# If you set MASS_EMAIL_WHERE, only matching records will be emailed.
# We send *separate* emails for each user, so that users won't be able
# to learn of each other's email addresses.
# We do *NOT* try to localize, for speed.
desc 'Send a mass email (e.g., a required GDPR notification)'
task mass_email: :environment do
  subject = ENV.fetch('MASS_EMAIL_SUBJECT', nil)
  body = ENV.fetch('MASS_EMAIL_BODY', nil)
  where_condition = ENV['MASS_EMAIL_WHERE'] || 'true'
  raise if !subject || !body

  User.where(where_condition).find_each do |u|
    UserMailer.direct_message(u, subject, body).deliver_now
    Rails.logger.info "Mass notification sent to user id #{u.id}"
  end
end

# Run this task periodically if we want to test the
# install-badge-dev-environment script
desc 'check that install-badge-dev-environment works'
task test_dev_install: :no_rails do
  puts 'Updating test-dev-install branch'
  sh <<-TEST_BRANCH_SHELL
    git checkout test-dev-install
    git merge --no-commit main
    git checkout HEAD circle.yml
    git commit -a -s -m "Merge main into test-dev-install"
    git push origin test-dev-install
    git checkout main
  TEST_BRANCH_SHELL
end

# Run some slower tests. Doing this on *every* automated test run would be
# slow things down, and the odds of them being problems are small enough
# that the slowdown is less worthwhile.  Also, some of the tests (like the
# CORS tests) can interfere with the usual test setups, so again, they
# aren't worth running in the "normal" automated tests run on each commit.
desc 'Run slow tests (e.g., CORS middleware stack location)'
task slow_tests: :no_rails do
  # Test CORS library middleware stack location check in environments.
  # Because of the way it works, Rack::Cors *must* be first in the Rack
  # middleware stack, as documented here: https://github.com/cyu/rack-cors
  # This test verifies this precondition, because it'd be easy to
  # accidentally cause this assumption to fail as code is changed and
  # gems are added or updated.
  # This is a slow test (we bring up a whole environment).
  %w[production development test].each do |environment|
    command = "RAILS_ENV=#{environment} rake middleware"
    result = IO.popen(command).readlines.grep(/^use /).first.chomp
    Kernel.abort("Misordered #{command}") unless result == 'use Rack::Cors'
  end
end

# Search for & print matching email address.
# Presumes we are in a Rails environment
def real_search_email(email)
  # Trivial email validation check. This isn't sophisticated, this is primarily
  # to prevent swapping the email & name fields when calling search_user.
  raise ArgumentError unless /.+@.+/.match?(email)

  results = User.where(email: email).select('id, name, email, original_email').pluck(
    :id, :name
  )
  puts results
end

# Search for a given user email address.
desc 'Search for users with given email (for GDPR requests)'
task search_email: :environment do
  ARGV.shift # Drop rake task name
  ARGV.shift if ARGV.first == '--' # Skip garbage
  email = ARGV.first
  puts "Searching for email '#{email}'; matching ids and names are:"
  real_search_email(email)
  puts 'End of results.'
  exit(0) # Work around rake
end

# Search for & print matching name.
# Presumes we are in a Rails environment
def real_search_name(name)
  name_downcase = name.downcase
  results = User.where('lower(name) LIKE ?', "%#{name_downcase}%")
                .select('id, name, email, original_email')
                .pluck(:id, :name)
  puts results
end

# Search for a given user name.
# Note: This is slow, because we don't have an index for this.
# We instead must linerarly search the database.
# However, we only get 1-5 requests/month, the queries are from a
# trusted source, and speed isn't critical, so we haven't bothered.
# We use a case-mapped search and LIKE, to greatly reduce the risk of
# failing to find the user name.
desc 'Search for users with given case-insensitive name (for GDPR requests)'
task search_name: :environment do
  ARGV.shift # Drop rake task name
  ARGV.shift if ARGV.first == '--' # Skip garbage
  name = ARGV.first
  puts "Searching for name '#{name}' ignoring case; matching ids and names are:"
  real_search_name(name)
  puts 'End of results.'
  exit(0) # Work around rake
end

# Search for a given user name AND email address.
desc 'Search for users with NAME and EMAIL (for GDPR requests)'
task search_user: :environment do
  ARGV.shift # Drop rake task name
  ARGV.shift if ARGV.first == '--' # Skip garbage
  name = ARGV.first
  email = ARGV[1]
  puts "Searching for name '#{name}', email #{email} (ignoring case for both)"
  real_search_name(name)
  real_search_email(email)
  puts 'Done.'
  exit(0) # Work around rake
end

desc 'Search stdin tab-separated values "Name" and "Email 1" (for GDPR)'
task search_users_tsv: :environment do
  # Read 1 line, which are the tab-separated-value headers
  # Find the column numbers for 'Name' and 'Email 1', case-insensitive
  # (if no 'Email 1', try 'Email').
  header_line = STDIN.readline.chomp
  headers = header_line.split("\t")

  # Find column indices case-insensitively
  name_col = headers.find_index { |h| h.casecmp('name').zero? }
  email_col = headers.find_index { |h| h.casecmp('email 1').zero? } ||
              headers.find_index { |h| h.casecmp('email').zero? }

  unless name_col && email_col
    puts "Error: Could not find columns 'Name' and 'Email[ 1]'"
    puts "Found headers: #{headers.inspect}"
    exit(1)
  end

  # In a loop, read a line from stdin, it's tab separated.
  # Find 'name' and 'email' from corresponding columns
  # In the loop, find them.
  STDIN.each_line do |line|
    fields = line.chomp.split("\t")
    name = fields[name_col]&.strip
    email = fields[email_col]&.strip

    if name.present?
      real_search_name(name)
    end
    if email.present?
      real_search_email(email)
    end
    puts '---'
  end
end

# Helper function, escape characters for shell
def shell_escape(s)
  # Prepend `\` in front of chars unless A-Za-z0-9._@
  return '""' if s.blank?

  # Escape by surrounding with double quotes and escaping double quotes and backslashes
  '"' + s.gsub('\\', '\\\\').gsub('"', '\\"') + '"'
end

def shell_escape_if_known(s)
  if s.blank? || s == '??'
    'UNKNOWN'
  else
    shell_escape(s)
  end
end

desc 'Search remotely stdin tab-separated values "Name" and "Email" (for GDPR)'
task search_remote_users_tsv: :environment do
  # Read 1 line, which are the tab-separated-value headers
  # Find the column numbers for 'Name' and 'Email 1', case-insensitive
  # (if no 'Email 1', try 'Email').
  header_line = STDIN.readline.chomp
  headers = header_line.split("\t")

  # Find column indices case-insensitively
  name_col = headers.find_index { |h| h.casecmp('name').zero? }
  email_col = headers.find_index { |h| h.casecmp('email 1').zero? } ||
              headers.find_index { |h| h.casecmp('email').zero? }
  email2_col = headers.find_index { |h| h.casecmp('email 2').zero? }

  unless name_col && email_col
    puts "Error: Could not find columns 'Name' and 'Email[ 1]'"
    puts "Found headers: #{headers.inspect}"
    exit(1)
  end

  # In a loop, read a line from stdin, it's tab separated.
  # Find 'name' and 'email' from corresponding columns
  # We're passing through a remote shell so we must shell escape everything.
  STDIN.each_line do |line|
    fields = line.chomp.split("\t")
    name = shell_escape_if_known(fields[name_col]&.strip)
    email = shell_escape_if_known(fields[email_col]&.strip&.delete_prefix('email: '))

    system("script/heroku_run production-bestpractices rake search_user -- #{name} #{email}")
    if email2_col
      email2 = shell_escape_if_known(fields[email2_col]&.strip)
      if email2 != 'UNKNOWN'
        system("script/heroku_run production-bestpractices rake search_email -- #{email2}")
      end
    end
    puts '---'
  end
end

desc 'Update Database list of bad passwords from raw-bad-passwords-lowercase'
task update_bad_password_db: :environment do
  BadPassword.force_load
end

desc 'Update SVG badge images from shields.io'
task update_badge_images: :no_rails do
  # require 'Paleta'
  sh 'curl -o app/assets/images/badge_static_passing.svg ' \
     'https://img.shields.io/badge/openssf_best_practices-passing-4c1'
  sh 'curl -o app/assets/images/badge_static_silver.svg ' \
     'https://img.shields.io/badge/openssf_best_practices-silver-c0c0c0'
  sh 'curl -o app/assets/images/badge_static_gold.svg https://img.shields.io/badge/openssf_best_practices-gold-ffd700'
  100.times do |percent|
    # scale "color" to be greener as we approach passing, to provide a
    # visual indication of progress for those who can see color
    color = Paleta::Color.new(:hsl, (percent * 0.45) + 15, 85, 43).hex
    puts(color)
    sh "curl -o app/assets/images/badge_static_#{percent}.svg " \
       'https://img.shields.io/badge/openssf_best_practices-in_progress_' \
       "#{percent}%25-#{color}"
  end
  # TODO: Capture widths
  sh <<-CAPTURE_WIDTHS
    file='app/assets/images/badge_static_widths.txt'
    echo '{' > "$file"
    for level in passing silver gold $(seq 0 99)
    do
      width=$(grep -Eo 'width="[0-9]*"' app/assets/images/badge_static_"$level".svg | head -1 | tr -dc '0-9')
      echo "  '${level}': ${width}," >> "$file"
    done
    echo '}' >> "$file"
  CAPTURE_WIDTHS
  puts <<-REMINDERS
    Reminders:
    Extract app/assets/images/badge_static_widths.txt into app/models/badge.rb
    cp -p app/assets/images/badge_static_passing.svg \
          test/fixtures/files/badge-passing.svg
    cp -p app/assets/images/badge_static_silver.svg \
          test/fixtures/files/badge-silver.svg
    cp -p app/assets/images/badge_static_gold.svg \
          test/fixtures/files/badge-gold.svg
    cp -p app/assets/images/badge_static_88.svg \
          test/fixtures/files/badge-88.svg
  REMINDERS
end

desc 'Generate unsubscribe URL for email address in brackets'
task :generate_unsubscribe_url, [:email] => :environment do |_t, args|
  if args.email.blank?
    puts 'Error: Email address is required'
    puts 'Usage: rake generate_unsubscribe_url[user@example.com]'
    exit 1
  end

  email = args.email.strip

  # Invoking the helper is complicated because it calls Rails libraries.
  # Configure URL options for the rake environment (read-only)
  base_url = ENV['PUBLIC_HOSTNAME'] || 'bestpractices.dev'
  protocol = Rails.application.config.force_ssl ? 'https' : 'http'

  # Create a simple module that provides URL options without modifying globals
  url_helper =
    Module.new do
      include Rails.application.routes.url_helpers
      include UnsubscribeHelper

      define_method :default_url_options do
        { host: base_url, protocol: protocol }
      end
    end

  # Extend an object with our helper module
  helper_instance = Object.new.extend(url_helper)

  # Generate URL (nil locale lets browser preference determine locale)
  url = helper_instance.generate_unsubscribe_url(email, locale: nil)
  puts url
end

# Fields to check for markdown optimization analysis.
# Defined as a method to allow lazy loading (Project may not be available
# at rake file load time).
def md_optimization_fields
  @md_optimization_fields ||= [
    *Project::ALL_CRITERIA_JUSTIFICATION_STRINGS, 'description'
  ].freeze
end

# Categorize a field's content for markdown optimization analysis.
# @param content [String, nil] The field content to categorize
# @return [Symbol] The category (:is_nil, :blank, :prefixed_url,
#                  :markdown_unnecessary, or :call_markdown_processor)
def categorize_markdown_content(content)
  return :is_nil if content.nil?
  return :blank if content.blank?

  stripped = content.to_s.strip
  if stripped.match(MarkdownProcessor::PREFIXED_URL_REGEX)
    :prefixed_url
  elsif stripped.match?(MarkdownProcessor::MARKDOWN_UNNECESSARY)
    :markdown_unnecessary
  else
    :call_markdown_processor
  end
end

# Process a single project's markdown fields for optimization analysis.
# @param project [Project] The project to analyze
# @param processor [Redcarpet::Markdown] The markdown processor
# @param counts [Hash] Hash to accumulate category counts
def analyze_project_markdown(project, processor, counts)
  puts "Project #{project.id} (#{project.name}):"
  md_optimization_fields.each do |field|
    content = project[field]
    category = categorize_markdown_content(content)
    counts[category] += 1
    # Check that we *can* render this as markdown.
    # This will help us detect errors in the markdown processor.
    if category != :is_nil && category != :blank
      processor.render(content.to_s.strip)
    end
  end
  # Project description is also shown truncated, so make sure we
  # can also render *that* as markdown.
  # See app/views/projects/_table.html.erb:31-33:
  short_description = project.description.to_s.truncate(160, separator: ' ')
  processor.render(short_description)
end

desc 'Print markdown optimization information and verify processability.'
# Use :environment to bring in Rails
task markdown_optimizations: :environment do
  projects = Project.order(:id) # rubocop:disable Rails/OrderById

  # Guard clause: Exit early if there is nothing to process
  if projects.none?
    puts 'No projects found. Exiting.'
    next # Use 'next' to exit the task block early
  end

  renderer = Redcarpet::Render::HTML.new(
    InvokeRedcarpet::REDCARPET_MARKDOWN_RENDERER_OPTS
  )
  processor = Redcarpet::Markdown.new(
    renderer, InvokeRedcarpet::REDCARPET_MARKDOWN_PROCESSOR_OPTS
  )

  counts = Hash.new(0) # default count is 0

  projects.each do |project|
    analyze_project_markdown(project, processor, counts)
  end
  puts counts
  puts "\nFinal results:"
  puts "Number of projects = #{Project.count}"
  texts = counts.values.sum
  puts "Number of texts = #{texts}"
  nil_texts = counts[:is_nil]
  counts.delete(:is_nil)
  non_nil_texts = counts.values.sum
  puts "Number of nil texts = #{nil_texts} (#{(100 * nil_texts.to_f / texts).round(2)}%)"
  puts "Number of non-nil texts = #{non_nil_texts} (#{(100 * non_nil_texts.to_f / texts).round(2)}%)"
  puts "\nStatistics among the non-nil texts:"
  counts.each do |key, value|
    puts "Category #{key} count=#{value} (#{(100 * value.to_f / non_nil_texts).round(2)}%)"
  end
end

desc 'Print hello as simple smoke test.'
task hello: :no_rails do
  puts 'Hello'
end
