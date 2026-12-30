# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # Have a local AI fill in a worksheet about broken links. It runs in its own
  # workspace (a directory) in a compartment, so a web page that misleads it
  # can't make it change our files. We treat its answers as untrusted.
  #
  # Each time, it works in a new subdirectory with an unpredictable name. So
  # if an earlier one is somehow still running, or left files, it can't
  # affect this one's answers.
  #
  # We log what it says next to its workspace, not in it. If the log were in
  # it, the AI could make it a symbolic link to a file we'd then overwrite.
  class Ai
    class Error < StandardError; end

    PROMPT = File.read(File.join(__dir__, 'ai_prompt.txt')).freeze
    WORKSHEET = 'links.txt'
    MAX_WORKSHEET_BYTES = 500_000

    # @param directory [String] its workspace
    # @param timeout [Numeric] seconds to allow for each worksheet, plus
    # @param link_timeout [Numeric] seconds to allow for each link in it
    # @param stop_seconds [Numeric] how long to let it clean up after that
    # @param command [Array<String>] we add the prompt as the last argument
    def initialize(directory, timeout: 600, link_timeout: 120, stop_seconds: 30, command: %w[compart pi -p])
      @directory = directory
      @timeout = timeout
      @link_timeout = link_timeout
      @stop_seconds = stop_seconds
      @command = command
      @log = "#{directory}.log"
      FileUtils.mkdir_p(directory)
    end

    # @param worksheet [String]
    # @param links [Integer] how many links it asks about
    # @param clones [Array<String>] directories of Git clones to share with it
    # @return [String, nil] the worksheet, filled in. If the AI took too long,
    #   that's only what it had finished; nil if we can't read it.
    # @raise [Error] if we couldn't run it, or couldn't stop it
    def fill_in(worksheet, links: 1, clones: [])
      job = File.join(@directory, "job-#{SecureRandom.hex(8)}")
      file = set_up(job, worksheet, clones)
      seconds = @timeout + (links * @link_timeout)
      log "=== #{Time.now.utc.iso8601} #{File.basename(job)}\n#{worksheet}"
      run(prompt(File.basename(job), seconds), seconds)
      read(file).tap { |filled| log "=== Filled in:\n#{filled}" }
    ensure
      FileUtils.rm_rf(job) # Its links to clones would keep the space in use
    end

    # @param clone [String] its directory
    # @return [String] what the AI's version is called
    def self.clone_name(clone)
      "#{File.basename(clone)}.git"
    end

    private

    # @return [String] the worksheet's file
    def set_up(job, worksheet, clones)
      FileUtils.mkdir_p(job)
      clones.each { |clone| share_clone(clone, File.join(job, self.class.clone_name(clone))) }
      File.join(job, WORKSHEET).tap { |file| File.write(file, worksheet) }
    end

    # The AI can see only its workspace, so the clone must be there. Use hard
    # links for its objects (nearly all of it), so we don't write them twice.
    # Copy the rest: a misled AI could change its configuration, which can
    # make Git run any command, so it mustn't share ours. For the same
    # reason, never run Git on the AI's version ourselves.
    def share_clone(clone, shared)
      FileUtils.mkdir_p(shared)
      FileUtils.cp_r(Dir.glob("#{clone}/{HEAD,config,packed-refs,refs}"), shared)
      FileUtils.cp_lr("#{clone}/objects", shared)
    rescue Errno::EXDEV
      raise Error, "#{@directory} must be on the same filesystem as #{clone}, so we can use hard links"
    end

    # Don't follow a symbolic link, in case the AI made one to another file.
    def read(file)
      return unless File.file?(file) && File.realpath(file) == File.join(File.realpath(@directory), file.delete_prefix(@directory))

      # With a limit, Ruby gives us bytes, not text (and nil if it's empty).
      String.new(File.read(file, MAX_WORKSHEET_BYTES).to_s, encoding: Encoding::UTF_8).scrub
    end

    def log(text)
      File.write(@log, "#{text}\n", mode: 'a')
    end

    def run(prompt, seconds)
      status = Subprocess.run([*@command, prompt], seconds, @stop_seconds, chdir: @directory, out: [@log, 'a'])
      return log('We stopped it because it took too long.') unless status

      raise Error, "#{@command.join(' ')} failed; see #{@log}" unless status.success?
    rescue Subprocess::StillRunning => e
      raise Error, e.message
    rescue SystemCallError => e
      raise Error, "Can't run #{@command.first}: #{e.message}"
    end

    def prompt(job, seconds)
      format(PROMPT, job: job, worksheet: WORKSHEET, minutes: (seconds / 60).floor)
    end
  end
end
