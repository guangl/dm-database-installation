# frozen_string_literal: true

# 发布物可直接通过管道执行，目标主机无需仓库、Ruby 或额外下载。
ROOT = File.expand_path('..', __dir__)
MODULES = {
  'install' => %w[cli platform catalog media directories resources target rollback download account record database services main],
  'uninstall' => %w[cli record account services objects main]
}.freeze

def render(command, modules)
  paths = ['src/shared.sh'] + modules.map { |name| "src/#{command}/#{name}.sh" }
  header = <<~SH
    #!/usr/bin/env bash
    # 单机开发环境专用，禁止用于生产环境。完整解析末尾的命令组后才执行。
    # 由 scripts/build.rb 生成。请修改 src/ 下的源码后重新生成。
  SH
  sections = paths.map do |path|
    "# --- #{path} ---\n" + File.read(File.join(ROOT, path), encoding: 'UTF-8')
  end
  ([header] + sections).join("\n")
end

abort '用法：ruby scripts/build.rb [--check]' unless ARGV.empty? || ARGV == ['--check']
stale = []
MODULES.each do |command, modules|
  filename = "#{command}-dameng-dm8-standalone-linux.sh"
  target = File.join(ROOT, filename)
  content = render(command, modules)
  next if File.file?(target) && File.executable?(target) && File.binread(target) == content.b

  if ARGV.empty?
    File.binwrite(target, content)
    File.chmod(0755, target)
    puts "已生成 #{filename}"
  else
    stale << filename
  end
end

abort "分发脚本需要更新，请运行 ruby scripts/build.rb：#{stale.join('、')}" unless stale.empty?
