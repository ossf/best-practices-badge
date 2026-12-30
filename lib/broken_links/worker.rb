# frozen_string_literal: true

# Copyright the Linux Foundation and the
# OpenSSF Best Practices badge contributors
# SPDX-License-Identifier: MIT

module BrokenLinks
  # Runs script/broken_links_worker.rb, normally in a compartment, to do our
  # riskiest work: Git, and parsing HTML. They're large C programs that parse
  # whatever a stranger's server sends. If one is hijacked, it can lie to us,
  # but it can't reach our files or our Heroku login. So treat its answers as
  # untrusted.
  #
  # It's separate from the AI's compartment, so a misled AI can't change the
  # Git history that we check its answers with.
  #
  # We start it when it's first needed, and then keep it running.
  class Worker
    # We can't start it (or can't stop it), so we can't go on.
    class Error < StandardError; end

    # It stopped, took too long, or made no sense. Something in a project's
    # data probably caused that. The next request starts another one.
    class Failed < StandardError; end

    START_SECONDS = 60
    STOP_SECONDS = 15
    # JSON can need 6 bytes for one, e.g., "\u0000"
    MAX_ANSWER_BYTES = 6 * 110.megabytes
    CLONES = 'clones'

    # Run a block with a worker, and then stop it.
    # @param workspace [String] its directory
    # @param compart [String, nil] the command, nil to use no compartment
    # @yieldparam worker [Worker]
    # @return what the block returns
    def self.open(workspace, compart: 'compart')
      FileUtils.mkdir_p(workspace)
      Ram.with_directory do |private_ram|
        ram = compart ? Ram.of_compartment(workspace, command: compart) : private_ram
        ram_inside = compart ? Ram::DIRECTORY : ram
        worker = new(workspace, ram: ram, ram_inside: ram_inside, launcher: compart ? [compart, 'sh'] : [])
        begin
          yield worker
        ensure
          worker.stop
        end
      end
    end

    # @param workspace [String] its directory
    # @param ram [String, nil] a directory in RAM that it can use
    # @param ram_inside [String, nil] what the worker calls that
    # @param launcher [Array<String>] what to put before its command
    def initialize(workspace, ram: nil, ram_inside: ram, launcher: [])
      @workspace = workspace
      @ram = ram
      @ram_inside = ram_inside
      @launcher = launcher
      @log = "#{workspace}.log"
      @id = 0
    end

    # @return [String, nil] where it puts clones in RAM, nil if it can't
    def ram_clones
      "#{@ram_inside}/#{CLONES}" if @ram
    end

    # @param path [String] what the worker calls a file in a clone directory
    # @return [String] what we call it
    def outside(path)
      ram_clones && path.start_with?(ram_clones) ? "#{@ram}#{path.delete_prefix(@ram_inside)}" : File.join(@workspace, path)
    end

    # @param request [Hash] see the program
    # @param seconds [Numeric] how long to wait for its answer
    # @return [Hash{String=>Object}] its answer
    # @raise [Failed] if there's no usable answer
    # @raise [Error] if we can't start it
    def ask(request, seconds)
      start unless @pid
      @id += 1
      answer =
        Timeout.timeout(seconds) do
          @input.puts(JSON.generate(request.merge(id: @id)))
          JSON.parse(@output.gets("\n", MAX_ANSWER_BYTES).to_s)
        end
      return answer if answer.is_a?(Hash) && answer['id'] == @id

      raise Failed, 'its answer was for something else'
    rescue Timeout::Error, JSON::ParserError, Errno::EPIPE, Failed => e
      stop(0)
      raise Failed, "Our worker failed (see #{@log}): #{e.class}: #{e.message.truncate(100)}"
    end

    # Delete its clones. If that fails, starting another one does it.
    def clear
      ask({ do: 'clear' }, START_SECONDS) if @pid
    rescue Failed => e
      warn e.message
    end

    # @param seconds [Numeric] how long to wait for it to end by itself
    def stop(seconds = STOP_SECONDS)
      return unless @pid

      @input.close
      Timeout.timeout(seconds.nonzero? || 0.01) { Process.wait(@pid) }
    rescue Timeout::Error
      force_stop
    ensure
      @output&.close
      @pid = @input = @output = nil
    end

    private

    def force_stop
      Subprocess.stop(@pid, STOP_SECONDS)
    rescue Subprocess::StillRunning => e
      raise Error, e.message
    end

    def start
      FileUtils.mkdir_p(@workspace)
      command = @launcher + WorkerProgram.command([ram_clones, CLONES].compact)
      @pid, @input, @output = WorkerProgram.start(command, @workspace, @log)
      return if ready?

      stop(0)
      raise Error, "Can't start our worker; see #{@log}. If its workspace is new, first run: " \
                   "(cd #{@workspace} && compart sh true)"
    rescue SystemCallError => e
      raise Error, "Can't start our worker: #{e.message}"
    end

    # Its launcher might say something first.
    def ready?
      Timeout.timeout(START_SECONDS) do
        100.times do
          line = @output.gets("\n", 1000)
          return line == "READY\n" if line.nil? || line == "READY\n"
        end
      end
      false
    rescue Timeout::Error
      false
    end
  end
end
