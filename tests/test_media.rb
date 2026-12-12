# frozen_string_literal: true

require 'minitest/autorun'
require 'open3'

# 直接加载选包逻辑，向标准输入传入目录快照，不访问下载站。
class MediaTest < Minitest::Test
  CATALOG = File.expand_path('../src/install/selection.sh', __dir__)
  RH7 = "X86\trhel7\thttps://download.dameng.com/eco/adapter/DM8/rh7.zip\n"
  CENTOS7 = "X86\tcentos7\thttps://download.dameng.com/eco/adapter/DM8/centos7.zip\n"
  RESOLVE = <<~'SH'
    set -euo pipefail
    . "$1"
    cpu=x86_64
    os_id=$2
    version=13
    fetch() { cat; }
    resolve_download
  SH

  def resolve(shell, os, catalog)
    Open3.capture3(shell, '-c', RESOLVE, shell, CATALOG, os, stdin_data: catalog)
  end

  %w[bash zsh].each do |shell|
    define_method("test_#{shell}_selects_by_distro_regardless_of_row_order") do
      {'debian' => RH7, 'arch' => CENTOS7}.each do |os, chosen|
        [CENTOS7 + RH7, RH7 + CENTOS7].each do |catalog|
          url, error, status = resolve(shell, os, catalog)
          assert status.success?, error
          assert_equal chosen.split("\t").last, url
        end
      end
    end

    define_method("test_#{shell}_rejects_ambiguous_or_invalid_primary_without_fallback") do
      [RH7 + RH7, RH7.sub('download.dameng.com', 'example.com'),
       RH7.sub('rh7.zip', '../rh7.zip'), RH7.chomp + "\textra\n"].each do |rows|
        url, _, status = resolve(shell, 'debian', rows + CENTOS7)
        refute status.success?
        assert_empty url
      end
    end
  end
end
