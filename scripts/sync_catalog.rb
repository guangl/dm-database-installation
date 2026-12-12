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

  def rows(fetch = method(:request))
    groups = fetch.call('page/data').fetch('dm8Data')
    groups = [groups] unless groups.is_a?(Array)
    entries = groups.flat_map { |group| platform_rows(group, fetch) }
    raise 'Empty native DM8 catalog' if entries.empty?
    entries.sort_by { |row| row.values_at(:version, :platform, :cpu, :os) }
  end

  def platform_rows(group, fetch)
    platform = group.fetch('type')
    return [] if platform.strip.upcase == 'DOCKER'
    version = group.fetch('dbVersionName')
    raise "Unexpected version: #{version}" unless version == 'DM8'
    cpus = group.fetch('dataSelectInfos')
    raise "Empty CPU list: #{platform}" if cpus.empty?

    cpus.flat_map do |cpu|
      systems = cpu.fetch('osInfos')
      raise "Missing OS list: #{cpu['cpuName']}" if systems.empty?
      systems.map do |system|
        ids = [group.fetch('dbVersion'), cpu.fetch('cpuId'), system.fetch('id')].map(&:to_s)
        path = download_path(ids, fetch)
        name = system.fetch('name').strip
        {version: version, platform: platform, cpu: cpu.fetch('cpuName').strip, os: name,
         os_release: os_release(path, name), url: "https://download.dameng.com#{path}"}
      end
    end
  end

  def download_path(ids, fetch)
    raise "Invalid catalog ids: #{ids}" unless ids.all? { |id| id.match?(/\A\d+\z/) }
    item = fetch.call("download/#{ids.join('/')}")
    raise "Unexpected package for #{ids}" unless item.values_at('dmVersion', 'cpu', 'os').map(&:to_s) == ids
    path = item.fetch('url')
    raise "Unexpected download path: #{path}" unless path.start_with?('/eco/') && !path.split('/').include?('..')
    path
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
    rows.each_with_object(+'') do |row, index|
      target = row[:os_release]
      next unless target
      fields = [row.fetch(:cpu), target.values_at(:id, :version_id, :service_pack).join, row.fetch(:url)]
      raise 'Invalid index field' if fields.any? { |field| field.match?(/[[:cntrl:]]/) || field.empty? }
      index << fields.join("\t") << "\n"
    end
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
