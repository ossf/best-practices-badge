# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

require 'pg'
require 'shellwords'
require 'tmpdir'

# Lets tests run where the usual PostgreSQL server can't be reached (e.g.,
# in a sandbox that hides its socket), by starting a private, disposable one
# from the installed PostgreSQL programs. Only test code may load this.
module TestPostgres
  # If any of these is set, somebody chose the server. Never replace it:
  # if it's broken, Rails must report that.
  SERVER_CHOSEN = %w[CI DATABASE_URL PGHOST].freeze

  # Runs until its stdin closes, which happens however our process ends
  # (even by SIGKILL), then stops the server and deletes its files.
  CLEANUP = 'cat; "$1/pg_ctl" -D "$2" -m immediate stop; rm -rf "$2"'

  module_function

  # Start a private server, and make this process and its children use it,
  # unless a server was chosen or the usual one accepts our login.
  # @return [void]
  def ensure_available
    return if SERVER_CHOSEN.any? { |name| ENV[name].present? } || login?

    start(`pg_config --bindir`.chomp, Dir.mktmpdir('pg', Rails.root.join('tmp')))
  end

  # We try to log in because an open port doesn't mean we may use it.
  # @return [Boolean] true if the usual server accepts our login
  def login?
    PG.connect(dbname: 'postgres').close
    true
  rescue PG::ConnectionBad
    false
  end

  # The server listens only on a Unix socket in dir, which only we can enter.
  # @param bin [String] directory of PostgreSQL's programs
  # @param dir [String] new empty directory for the server's files
  # @return [void]
  def start(bin, dir)
    puts "Can't log in to PostgreSQL; starting a private test server in #{dir}"
    # Keep a reference: garbage collection would close it, ending the server.
    @cleanup = IO.popen(['sh', '-c', CLEANUP, 'sh', bin, dir, { %i[out err] => File::NULL }],
                        'w', pgroup: true)
    # Closing waits for cleanup, which a sandbox may kill once we exit.
    # Minitest runs tests in its own at_exit handler, but registers it after
    # this one, so it runs first. Forked test workers must not do this.
    owner = Process.pid
    at_exit { @cleanup.close if Process.pid == owner }
    run("#{bin}/initdb", '-D', dir, '-A', 'trust', '-E', 'UTF8', '--no-sync')
    run("#{bin}/pg_ctl", '-D', dir, '-l', "#{dir}/log", '-o',
        "-F -c listen_addresses= -k #{dir.shellescape}", 'start')
    ENV['PGHOST'] = dir
    run("#{bin}/createdb", 'test')
  end

  # Run a command quietly, raising an exception if it fails.
  # @param command [Array<String>] the program and its arguments
  # @return [void]
  def run(*command)
    system(*command, out: File::NULL, exception: true)
  end
end
