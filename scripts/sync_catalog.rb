# frozen_string_literal: true
require 'json'
require 'open3'

module Catalog
  API = 'https://eco.dameng.com/eco-download-server/cpu/os/table'
  LINUX_URL = %r{\Ahttps://download\.dameng\.com/eco/adapter/DM8/(?:[A-Za-z0-9._-]+/)*(?:[A-Za-z0-9._-]+\.(?i:iso|zip)|DMInstall\.bin)\z}
  module_function

  def request(endpoint)
    body, status = Open3.capture2('curl', '--fail', '--silent', '--show-error', '--retry', '3',
                                  '--connect-timeout', '15', '--max-time', '60', "#{API}/#{endpoint}")
    raise "Request failed: #{endpoint}" unless status.success?
    response = JSON.parse(body)
    raise "Official API rejected #{endpoint}: #{response['message']}" unless response['success'] == true
    response.fetch('result')
  end

  def os_release(path, name)
    match = path.match(/_(rh|centos|ubuntu|kylin|uos|debian|openeuler)(\d+(?:\.\d+)*)(?:_(sp\d+))?_64\.(?:zip|iso)\z/i)
    unless match
      label = name.downcase.gsub('统信 ', '').gsub('麒麟', 'kylin').delete(' ')
      match = label.match(/\A(rhel|centos|ubuntu|kylin|uos|debian|openeuler)(\d+(?:\.\d+)*)(sp\d+)?\z/)
    end
    return unless match
    id, version, pack = match.captures
    {id: id.downcase.sub(/\Arh\z/, 'rhel'), version_id: version, service_pack: pack.to_s.downcase}
  end

  # 与安装器的 TSV 匹配规则保持一致，拒绝无法唯一选包的快照。
  def linux_index(rows)
    entries = {}
    rows.each do |row|
      target = row[:os_release]
      next unless target

      cpu = row.fetch(:cpu)
      label = target.values_at(:id, :version_id, :service_pack).join
      url = row.fetch(:url)
      if [cpu, label].any? { |field| field.empty? || field.match?(/[[:cntrl:]]/) }
        raise 'Invalid index field'
      end
      raise "Invalid Linux package URL: #{url}" unless LINUX_URL.match?(url) && !url.include?('..')

      key = [cpu.downcase, label.downcase]
      raise "Duplicate Linux target: #{cpu} / #{label}" if entries.key?(key)

      entries[key] = "#{cpu}\t#{label}\t#{url}\n"
    end
    raise 'Empty Linux package index' if entries.empty?

    entries.values.join
  end

  def resolve_package(group, cpu, system)
    ids = [group.fetch('dbVersion'), cpu.fetch('cpuId'), system.fetch('id')].map(&:to_s)
    raise "Invalid catalog ids: #{ids}" unless ids.all? { |id| id.match?(/\A\d+\z/) }

    item = request("download/#{ids.join('/')}")
    raise "Unexpected package for #{ids}" unless item.values_at('dmVersion', 'cpu', 'os').map(&:to_s) == ids

    path = item.fetch('url')
    raise "Unexpected download path: #{path}" unless path.start_with?('/eco/') && !path.split('/').include?('..')

    name = system.fetch('name').strip
    {version: group.fetch('dbVersionName'), platform: group.fetch('type'), cpu: cpu.fetch('cpuName').strip,
     os: name, os_release: os_release(path, name), url: "https://download.dameng.com#{path}"}
  end

  def rows
    groups = request('page/data').fetch('dm8Data')
    groups = [groups] unless groups.is_a?(Array)
    entries = []
    groups.each do |group|
      platform = group.fetch('type')
      next if platform.strip.upcase == 'DOCKER'
      version = group.fetch('dbVersionName')
      raise "Unexpected version: #{version}" unless version == 'DM8'
      cpus = group.fetch('dataSelectInfos')
      raise "Empty CPU list: #{platform}" if cpus.empty?
      cpus.each do |cpu|
        systems = cpu.fetch('osInfos')
        raise "Missing OS list: #{cpu['cpuName']}" if systems.empty?
        systems.each { |system| entries << resolve_package(group, cpu, system) }
      end
    end
    raise 'Empty native DM8 catalog' if entries.empty?
    entries.sort_by { |row| row.values_at(:version, :platform, :cpu, :os) }
  end

  def write(rows, json_path, index_path = nil)
    index = linux_index(rows) if index_path
    File.write(json_path, JSON.pretty_generate(rows) + "\n")
    File.write(index_path, index) if index_path
  end
end

if $PROGRAM_NAME == __FILE__
  rows = Catalog.rows
  Catalog.write(rows, ARGV.fetch(0), ARGV[1])
  puts "Resolved #{rows.size} official database package links"
end
