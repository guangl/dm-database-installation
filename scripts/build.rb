# frozen_string_literal: true

# 保留可单独下载、通过管道执行的入口，目标机不需要 Ruby 或仓库中的其他文件。
ROOT = File.expand_path('..', __dir__)
SOURCES = {
  'install' => %w[
    options platform selection resources preflight shared/systemd shared/record target
    shared/objects rollback shared/profile transaction media account record database services main
  ],
  'uninstall' => %w[
    options shared/record record account shared/systemd services shared/objects objects shared/profile profile main
  ]
}.freeze

abort '用法：ruby scripts/build.rb [--check]' unless [[], ['--check']].include?(ARGV)
stale = []
SOURCES.each do |command, modules|
  name = "#{command}-dameng-dm8-standalone-linux.sh"
  output = File.join(ROOT, name)
  parts = modules.map do |mod|
    directory = mod.include?('/') ? 'src' : "src/#{command}"
    path = "#{directory}/#{mod}.sh"
    "# #{path}\n#{File.read(File.join(ROOT, path), encoding: 'UTF-8')}"
  end
  script = "#!/usr/bin/env bash\n# 由 ruby scripts/build.rb 生成，请修改 src/ 中的源文件。\n" + parts.join("\n")
  next if File.executable?(output) && File.read(output, encoding: 'UTF-8') == script

  if ARGV.empty?
    File.write(output, script, encoding: 'UTF-8')
    File.chmod(0o755, output)
  else
    stale << name
  end
end
abort "请执行 ruby scripts/build.rb 更新 #{stale.join(', ')}" unless stale.empty?
