# frozen_string_literal: true

# Do the riskiest work for script/fix_broken_links: run Git, and parse HTML,
# on data that may be hostile. lib/broken_links/worker.rb starts this, in a
# compartment, and sends requests; don't run it yourself.
#
# Each request is a line of JSON, and so is each answer. Arguments: the
# directories where requests put clones. We own those, and delete them.
#
# Copyright the Linux Foundation and the OpenSSF Best Practices badge
# contributors
# SPDX-License-Identifier: MIT

require 'fileutils'
require 'json'
require 'open3'

NOT_CONTENT = 'script, style, nav, header, footer'
MAX_ERROR_BYTES = 10_000

# Run Git, with limits. When we stop reading, the pipe closes, so Git ends
# the next time it writes.
def git(request)
  most = request['max_output_bytes']
  Open3.popen3(request['environment'], *request['command'], **limits(request)) do |input, output, errors, waiter|
    input.close
    # Read both at once, or Git could wait forever for us to read the other.
    reader = Thread.new { first_part(errors) }
    text = output.read(most + 1).to_s
    output.close
    { output: utf8(text), too_long: text.bytesize > most, errors: utf8(reader.value), ok: waiter.value.success? }
  end
end

def limits(request)
  # Exceeding a limit would also dump core, which we don't want.
  { rlimit_fsize: request['max_file_bytes'], rlimit_core: 0 }.compact
end

# Read everything, but keep only the first part.
def first_part(stream)
  stream.read(MAX_ERROR_BYTES).to_s.tap { IO.copy_stream(stream, File::NULL) }
end

# The text of a page's main content
def text(request)
  require 'nokogiri'
  page = Nokogiri::HTML(request['html'])
  page.css(NOT_CONTENT).remove
  # Keep words apart that only tags separate
  { text: (page.at_css('main, article') || page).xpath('.//text()').map(&:text).join(' ') }
end

def clear(_request = nil)
  FileUtils.rm_rf(ARGV)
  {}
end

def utf8(text)
  text.dup.force_encoding(Encoding::UTF_8).scrub
end

$stdout.sync = true
clear
puts 'READY'
$stdin.each_line do |line|
  request = JSON.parse(line)
  answer =
    case request['do']
    when 'git' then git(request)
    when 'text' then text(request)
    when 'clear' then clear
    end
  puts JSON.generate(answer.merge(id: request['id']))
end
clear
