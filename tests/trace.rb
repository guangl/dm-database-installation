# frozen_string_literal: true

# Keep the simulated host outside the production line numbers. Never trace
# command text or arguments, which can include generated database passwords.
module Trace
  def self.script(host, source, name, shell = 'bash')
    prefix = host + "\n"
    dir = ENV['DM8_COVERAGE_DIR']
    if dir && shell == 'bash'
      require 'shellwords'
      file = Shellwords.escape(File.join(dir, "#{name}.hits"))
      offset = prefix.count("\n") + 1
      limit = offset + source.lines.size
      prefix << "exec 8>>#{file}; set -T; trap 'if (( LINENO > #{offset} && LINENO <= #{limit} )); then " \
                "printf \"%s\\n\" \"$((LINENO - #{offset}))\" >&8; fi' DEBUG\n"
    end
    prefix + source
  end
end
