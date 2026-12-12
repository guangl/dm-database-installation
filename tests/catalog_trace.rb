# Loaded by the catalog subprocess before its CLI entry point.
require 'coverage'
require 'json'
Coverage.start
at_exit do
  counts = Coverage.result.fetch(File.expand_path($PROGRAM_NAME))
  File.write('coverage.json', JSON.generate(counts.compact))
end
