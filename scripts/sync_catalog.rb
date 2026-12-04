# frozen_string_literal: true
require 'json'
require 'open3'

module Catalog
  API = 'https://eco.dameng.com/eco-download-server/cpu/os/table'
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
    match = path.match(/_(rh|centos|ubuntu|kylin|uos|debian|openeuler)([\d.]+)(?:_(sp\d+))?_64\.(?:zip|iso)\z/i)
    unless match
      label = name.downcase.gsub('统信 ', '').gsub('麒麟', 'kylin').delete(' ')
      match = label.match(/\A(rhel|centos|ubuntu|kylin|uos|debian|openeuler)([\d.]+)(sp\d+)?\z/)
    end
    return unless match
    id, version, pack = match.captures
    {id: id.downcase.sub(/\Arh\z/, 'rhel'), version_id: version, service_pack: pack.to_s.downcase}
  end

  def linux_index(rows)
    rows.map do |row|
      target = row[:os_release]
      next unless target
      fields = [row.fetch(:cpu), target.values_at(:id, :version_id, :service_pack).join, row.fetch(:url)]
      raise 'Invalid index field' if fields.any? { |field| field.match?(/[[:cntrl:]]/) || field.empty? }
      fields.join("\t") + "\n"
    end.join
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
        systems.each do |system|
          ids = [group.fetch('dbVersion'), cpu.fetch('cpuId'), system.fetch('id')].map(&:to_s)
          raise "Invalid catalog ids: #{ids}" unless ids.all? { |id| id.match?(/\A\d+\z/) }
          item = request("download/#{ids.join('/')}")
          raise "Unexpected package for #{ids}" unless item.values_at('dmVersion', 'cpu', 'os').map(&:to_s) == ids
          path = item.fetch('url')
          raise "Unexpected download path: #{path}" unless path.start_with?('/eco/') && !path.split('/').include?('..')
          name = system.fetch('name').strip
          entries << {version: version, platform: platform, cpu: cpu.fetch('cpuName').strip, os: name,
                      os_release: os_release(path, name), url: "https://download.dameng.com#{path}"}
        end
      end
    end
    raise 'Empty native DM8 catalog' if entries.empty?
    entries.sort_by { |row| row.values_at(:version, :platform, :cpu, :os) }
  end
end

if $PROGRAM_NAME == __FILE__
  rows = Catalog.rows
  File.write(ARGV.fetch(0), JSON.pretty_generate(rows) + "\n")
  File.write(ARGV.fetch(1), Catalog.linux_index(rows)) if ARGV[1]
  puts "Resolved #{rows.size} official database package links"
end
