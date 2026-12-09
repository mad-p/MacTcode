#!/usr/bin/env ruby
# frozen_string_literal: true

# MacTcode のクラッシュレポート（.ips）を集計してサマリーを表示する。
#
# 使い方:
#   ruby scripts/crash_summary.rb                       # 直近30日
#   ruby scripts/crash_summary.rb --days 7
#   ruby scripts/crash_summary.rb --since 2026-11-30 --until 2026-12-09
#   ruby scripts/crash_summary.rb path/to/MacTcode-xxxx.ips ...
#
# 外部 gem には依存しない（標準ライブラリのみ）。

require 'json'
require 'optparse'
require 'time'
require 'date'

APP_NAME = 'MacTcode'
BUNDLE_ID = 'jp.mad-p.inputmethod.MacTcode'

DEFAULT_DIRS = [
  File.expand_path('~/Library/Logs/DiagnosticReports'),
  File.expand_path('~/Library/Logs/DiagnosticReports/Retired'),
  '/Library/Logs/DiagnosticReports',
  '/Library/Logs/DiagnosticReports/Retired'
].freeze

# 既知のクラッシュパターン（スタック上位に含まれるシンボルで判定）
KNOWN_PATTERNS = [
  ['#75 handleEvent (_serverGetsFirstShotAtWindowEvents)', /_serverGetsFirstShotAtWindowEvents/],
  ['#75 deactivateServer', /deactivateServer_CommonWithClientWrapper/]
].freeze
KNOWN_PATTERN_DEPTH = 10

Crash = Struct.new(:file, :time, :version, :build, :os, :exception, :frames, :pattern, keyword_init: true)

# ---------------------------------------------------------------------------
# オプション

options = { days: nil, since: nil, until: nil, dirs: [], frames: 3, list: true }

parser = OptionParser.new do |o|
  o.banner = "Usage: #{File.basename($PROGRAM_NAME)} [options] [file.ips ...]"
  o.on('--since DATE', '集計開始日 (YYYY-MM-DD)') { |v| options[:since] = Date.parse(v) }
  o.on('--until DATE', '集計終了日 (YYYY-MM-DD, この日を含む。省略時は今日)') { |v| options[:until] = Date.parse(v) }
  o.on('--days N', Integer, '直近N日 (デフォルト: 30)') { |v| options[:days] = v }
  o.on('--dir DIR', 'レポートを探すディレクトリ (複数指定可)') { |v| options[:dirs] << File.expand_path(v) }
  o.on('--frames N', Integer, 'パターン分類に使うスタックフレーム数 (デフォルト: 3)') { |v| options[:frames] = v }
  o.on('--[no-]list', '個別クラッシュ一覧を表示する (デフォルト: 表示)') { |v| options[:list] = v }
  o.on('-h', '--help', 'このヘルプを表示') do
    puts o
    exit
  end
end

begin
  parser.parse!
rescue OptionParser::ParseError, Date::Error => e
  warn e.message
  warn parser
  exit 1
end

if options[:since] && options[:days]
  warn '--since と --days は同時に指定できません'
  exit 1
end

until_date = options[:until] || Date.today
since_date = options[:since] || (until_date - ((options[:days] || 30) - 1))
if since_date > until_date
  warn "期間が不正です: #{since_date} > #{until_date}"
  exit 1
end
range_start = Time.local(since_date.year, since_date.month, since_date.day)
range_end = Time.local(until_date.year, until_date.month, until_date.day) + 86_400 # 翌日0時（含まない）

# ---------------------------------------------------------------------------
# レポートの収集とパース

def candidate_files(args, dirs)
  return args.map { |f| File.expand_path(f) } unless args.empty?

  dirs = DEFAULT_DIRS if dirs.empty?
  dirs.flat_map do |dir|
    next [] unless File.directory?(dir) && File.readable?(dir)

    Dir.glob(File.join(dir, "#{APP_NAME}*.ips"))
  end.uniq
end

def parse_time(str)
  return nil if str.nil? || str.empty?

  Time.parse(str)
rescue ArgumentError
  nil
end

def frame_label(frame, images)
  if frame['symbol']
    frame['symbol']
  else
    image = images[frame['imageIndex'].to_i] || {}
    name = image['name'] || '???'
    "#{name}+0x#{frame['imageOffset'].to_i.to_s(16)}"
  end
end

def exception_label(body)
  ex = body['exception'] || {}
  parts = [ex['type'], ex['signal'] && "(#{ex['signal']})"].compact
  label = parts.join(' ')
  label = "bug_type #{body['_bug_type']}" if label.empty?
  label
end

def parse_ips(path)
  text = File.read(path, encoding: 'UTF-8')
  header_line, body_text = text.split("\n", 2)
  header = JSON.parse(header_line)
  name = header['app_name'] || header['name']
  bundle = header['bundleID']
  return nil unless name == APP_NAME || bundle == BUNDLE_ID

  body = body_text && !body_text.strip.empty? ? JSON.parse(body_text) : {}
  body['_bug_type'] = header['bug_type']

  threads = body['threads'] || []
  idx = body['faultingThread']
  thread = (idx && threads[idx]) || threads.find { |t| t['triggered'] } || {}
  images = body['usedImages'] || []
  frames = (thread['frames'] || []).map { |f| frame_label(f, images) }

  bundle_info = body['bundleInfo'] || {}
  version = bundle_info['CFBundleShortVersionString'] || header['app_version'] || '?'
  build = bundle_info['CFBundleVersion'] || header['build_version']

  os = header['os_version'] || body.dig('osVersion', 'train')

  Crash.new(
    file: path,
    time: parse_time(body['captureTime']) || parse_time(header['timestamp']) || File.mtime(path),
    version: version,
    build: build,
    os: os,
    exception: exception_label(body),
    frames: frames
  )
rescue JSON::ParserError, Errno::EACCES, Errno::ENOENT => e
  warn "読み込めませんでした: #{path} (#{e.class}: #{e.message.lines.first&.strip})"
  nil
end

def classify(crash, depth)
  top = crash.frames.first(KNOWN_PATTERN_DEPTH)
  KNOWN_PATTERNS.each do |label, re|
    return label if top.any? { |f| f.match?(re) }
  end
  sig = crash.frames.first(depth)
  sig = ['(スタックなし)'] if sig.empty?
  "#{crash.exception}: #{sig.join(' < ')}"
end

files = candidate_files(ARGV, options[:dirs])
crashes = files.filter_map { |f| parse_ips(f) }
crashes.select! { |c| c.time >= range_start && c.time < range_end }
crashes.each { |c| c.pattern = classify(c, options[:frames]) }
crashes.sort_by!(&:time)

# ---------------------------------------------------------------------------
# 出力

def version_label(crash)
  crash.build && crash.build != crash.version ? "#{crash.version} (#{crash.build})" : crash.version
end

def bar(count, max, width = 40)
  return '' if max.zero?

  n = (count.to_f / max * width).ceil
  '#' * n
end

def section(title)
  puts
  puts "== #{title} =="
end

puts "MacTcode クラッシュサマリー: #{since_date} 〜 #{until_date}"
puts "検索対象: #{files.size} ファイル / 期間内のクラッシュ: #{crashes.size} 件"

if crashes.empty?
  puts
  puts '期間内にクラッシュはありませんでした。'
  exit
end

# 日別
section '日別件数'
by_day = crashes.group_by { |c| c.time.to_date }
max = by_day.values.map(&:size).max
(since_date..until_date).each do |d|
  n = by_day[d]&.size || 0
  next if n.zero? && (since_date..until_date).count > 31 # 長期間のときは0件の日を省略

  printf("%s %s %4d %s\n", d.to_s, %w[日 月 火 水 木 金 土][d.wday], n, bar(n, max))
end

# バージョン別
section 'バージョン別件数'
by_version = crashes.group_by { |c| version_label(c) }
                    .sort_by { |_, cs| cs.first.time }
w = by_version.map { |v, _| v.size }.max
by_version.each do |v, cs|
  printf("%-#{w}s %4d  (%s 〜 %s)\n", v, cs.size,
         cs.first.time.strftime('%Y-%m-%d %H:%M'), cs.last.time.strftime('%Y-%m-%d %H:%M'))
end

# パターン別
section 'クラッシュパターン別件数'
by_pattern = crashes.group_by(&:pattern).sort_by { |_, cs| -cs.size }
by_pattern.each do |pat, cs|
  versions = cs.map(&:version).uniq.join(', ')
  printf("%4d  %s\n", cs.size, pat)
  printf("      バージョン: %s / 最終: %s\n", versions, cs.last.time.strftime('%Y-%m-%d %H:%M'))
end

# 個別一覧
if options[:list]
  section '個別クラッシュ一覧'
  crashes.each do |c|
    printf("%s  %-10s %s\n", c.time.strftime('%Y-%m-%d %H:%M:%S'), c.version, c.pattern)
    printf("    %s\n", c.file)
  end
end
