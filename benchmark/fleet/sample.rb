# frozen_string_literal: true

# Writes a line of JSON about the server to a file every few seconds:
#
#   systemd-run --unit fleet-sample --collect \
#     /opt/puppetlabs/puppet/bin/ruby /root/fleet/sample.rb --out /var/tmp/fleet/samples.jsonl
#
# Run it on the server. The figures come from /proc and the status services of
# OpenVox Server and OpenVoxDB.
require 'json'
require 'net/http'
require 'openssl'
require 'optparse'

options = { out: '/var/tmp/fleet/samples.jsonl', every: 10, server: 'https://localhost:8140', openvoxdb: 'http://localhost:8080' }
OptionParser.new do |o|
  o.on('--out FILE') { |v| options[:out] = v }
  o.on('--every SECONDS', Integer) { |v| options[:every] = v }
  o.on('--server URL') { |v| options[:server] = v }
  o.on('--openvoxdb URL', '"none" without OpenVoxDB') { |v| options[:openvoxdb] = v }
end.parse!

MB = 1_048_576

# The sampler only reads status pages on its own host, so it doesn't check the
# certificate, which isn't issued for localhost.
def status(url)
  uri = URI("#{url}/status/v1/services?level=debug")
  Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https', verify_mode: OpenSSL::SSL::VERIFY_NONE, open_timeout: 3, read_timeout: 25) do |http|
    JSON.parse(http.get(uri.request_uri).body)
  end
rescue StandardError
  nil
end

def jvm(services)
  metrics = services&.dig('status-service', 'status', 'experimental', 'jvm-metrics') or return {}
  pools = metrics['memory-pools']
  code = pools.select { |name, _| name.start_with?('Code') }.transform_values { |pool| pool['usage'] }
  {
    heap_used: metrics['heap-memory']['used'] / MB, heap_max: metrics['heap-memory']['max'] / MB,
    old_used: pools.find { |name, _| name.include?('Old Gen') }&.last&.dig('usage', 'used').to_i / MB,
    code_used: code.values.sum { |usage| usage['used'] } / MB, code_max: code.values.sum { |usage| usage['max'] } / MB,
    code_heaps: code.to_h { |name, usage| [name[%r{'(.*)'}, 1] || name, [usage['used'] / MB, usage['max'] / MB]] },
    metaspace: pools.dig('Metaspace', 'usage', 'used').to_i / MB, uptime: metrics['up-time-ms'] / 1000,
    gc_count: metrics['gc-stats'].values.sum { |gc| gc['count'] }, gc_ms: metrics['gc-stats'].values.sum { |gc| gc['total-time-ms'] },
  }
end

def jruby(services)
  metrics = services&.dig('jruby-metrics', 'status', 'experimental', 'metrics') or return {}
  {
    jrubies: metrics['num-jrubies'], free: metrics['num-free-jrubies'], waiting: metrics['requested-instances'].size,
    borrows: metrics['borrow-count'], wait_ms: metrics['average-wait-time'], borrow_ms: metrics['average-borrow-time'],
    queue_limit_hits: metrics['queue-limit-hit-count'], borrow_timeouts: metrics['borrow-timeout-count'],
  }
end

def cpu
  File.read('/proc/stat')[%r{^cpu +(.*)$}, 1].split.first(8).map(&:to_i)
end

# The resident memory of every Java process and of PostgreSQL, in MB.
def memory
  rss = Hash.new(0)
  Dir['/proc/[0-9]*/status'].each do |path|
    command = File.read(path.sub('status', 'cmdline')).tr("\0", ' ')
    name = { 'puppetserver' => 'puppetserver', 'puppetdb' => 'openvoxdb', 'openvoxdb' => 'openvoxdb' }.find { |word, _| command.include?('java') && command.include?(word) }&.last
    name ||= 'postgres' if command.start_with?('postgres')
    rss[name] += File.read(path)[%r{^RssAnon:\s+(\d+)}, 1].to_i / 1024 if name
  rescue SystemCallError
    next # the process is gone
  end
  rss
end

last = cpu
File.open(options[:out], 'a') do |file|
  file.sync = true
  loop do
    sleep options[:every]
    current = cpu
    ticks = current.zip(last).map { |a, b| a - b }
    last = current
    total = [ticks.sum, 1].max.to_f
    server = status(options[:server])
    database = (options[:openvoxdb] == 'none') ? nil : status(options[:openvoxdb])
    sample = {
      time: Time.now.to_f.round(3),
      busy: (100 * (total - ticks[3] - ticks[4] - ticks[7]) / total).round(1), iowait: (100 * ticks[4] / total).round(1), steal: (100 * ticks[7] / total).round(1),
      available: File.read('/proc/meminfo')[%r{^MemAvailable:\s+(\d+)}, 1].to_i / 1024, rss: memory,
      server: jvm(server).merge(jruby(server)),
    }
    sample[:openvoxdb] = jvm(database).merge(queue: database.dig('puppetdb-status', 'status', 'queue_depth')) if database
    file.puts JSON.generate(sample)
  end
end
