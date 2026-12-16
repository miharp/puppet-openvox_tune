# frozen_string_literal: true

# Simulates a fleet of agents. Run it on a host other than the server, with
# the agent's Ruby:
#
#   ruby agents.rb enroll --server puppet.example.com --nodes 500
#   ruby agents.rb run --server puppet.example.com --nodes 500 --fleet 1000,2000,3000 --minutes 10
#
# `enroll` gets a certificate for every node; the server has to sign them
# itself (autosign). `run` starts agent runs on a schedule, whether or not the
# server keeps up, and writes a line per request and per run to --out.
require 'csv'
require 'etc'
require 'fileutils'
require 'optparse'
require_relative 'agent'
require_relative 'fleet'

options = {
  server: 'puppet', port: 8140, nodes: 500, dir: '/var/tmp/fleet', features: 4,
  fleet: nil, minutes: 10.0, interval: 30.0, pattern: 'spread', burst_seconds: 60.0, drain: 120.0,
  facts_seconds: 3.0, apply_seconds: 12.0, change_rate: 0.1, cold: 0, processes: Etc.nprocessors, out: nil,
}
parser = OptionParser.new do |o|
  o.banner = 'Usage: agents.rb enroll|run [options]'
  o.on('--server NAME', 'the OpenVox Server, as named in its certificate') { |v| options[:server] = v }
  o.on('--port N', Integer) { |v| options[:port] = v }
  o.on('--nodes N', Integer, 'nodes with a certificate (500)') { |v| options[:nodes] = v }
  o.on('--dir DIR', 'where certificates and results go (/var/tmp/fleet)') { |v| options[:dir] = v }
  o.on('--features N', Integer, 'feature environments on the server; 0 for production only (4)') { |v| options[:features] = v }
  o.on('--fleet LIST', Array, 'fleet sizes to simulate, one after the other (--nodes)') { |v| options[:fleet] = v.map { |n| Integer(n) } }
  o.on('--minutes N', Float, 'minutes per fleet size (10)') { |v| options[:minutes] = v }
  o.on('--interval N', Float, 'minutes between two runs of a node (30)') { |v| options[:interval] = v }
  o.on('--pattern NAME', %w[spread burst], 'spread runs over the interval, or start them all together') { |v| options[:pattern] = v }
  o.on('--burst-seconds N', Float, 'how long the starts of a burst take (60)') { |v| options[:burst_seconds] = v }
  o.on('--facts-seconds N', Float, 'how long a node collects facts (3)') { |v| options[:facts_seconds] = v }
  o.on('--apply-seconds N', Float, 'how long a node applies its catalog (12)') { |v| options[:apply_seconds] = v }
  o.on('--change-rate N', Float, 'share of runs that change something (0.1)') { |v| options[:change_rate] = v }
  o.on('--cold N', Integer, 'nodes that start without any plugins, as new nodes do (0)') { |v| options[:cold] = v }
  o.on('--drain N', Float, 'seconds to wait at the end for runs in progress (120)') { |v| options[:drain] = v }
  o.on('--processes N', Integer, 'worker processes (one per CPU)') { |v| options[:processes] = v }
  o.on('--out DIR', 'results directory (DIR/results/<time>)') { |v| options[:out] = v }
end
command = parser.parse!.shift
abort parser.help unless %w[enroll run].include?(command)

SSL = File.join(options[:dir], 'ssl')
NODES = Fleet.nodes(options[:nodes], feature_environments: options[:features])

def certificate_path(node)
  File.join(SSL, "#{node.certname}.pem")
end

# --- Enrollment ---------------------------------------------------------------
def extension(oid, value)
  OpenSSL::X509::Extension.new(oid, OpenSSL::ASN1::UTF8String.new(value).to_der, false)
end

def signing_request(node, key)
  csr = OpenSSL::X509::Request.new
  csr.version = 0
  csr.subject = OpenSSL::X509::Name.new([['CN', node.certname, OpenSSL::ASN1::UTF8STRING]])
  csr.public_key = key.public_key
  # pp_role and pp_datacenter
  extensions = OpenSSL::ASN1::Sequence([extension('1.3.6.1.4.1.34380.1.1.13', node.role), extension('1.3.6.1.4.1.34380.1.1.19', node.datacenter)])
  csr.add_attribute(OpenSSL::X509::Attribute.new('extReq', OpenSSL::ASN1::Set([extensions])))
  csr.sign(key, OpenSSL::Digest.new('SHA256'))
end

def ca_client(options)
  http = Net::HTTP.new(options[:server], options[:port])
  http.use_ssl = true
  http.read_timeout = 600
  ca = File.join(SSL, 'ca.pem')
  if File.exist?(ca)
    http.ca_file = ca
  else
    # An agent's first request for the CA certificate isn't verified either.
    http.verify_mode = OpenSSL::SSL::VERIFY_NONE
  end
  http.start
end

def enroll_node(http, node, key)
  put = Net::HTTP::Put.new("/puppet-ca/v1/certificate_request/#{node.certname}", 'Content-Type' => 'text/plain')
  put.body = signing_request(node, key).to_pem
  response = http.request(put)
  abort "#{node.certname}: #{response.code} #{response.body}" unless response.is_a?(Net::HTTPSuccess)

  10.times do
    response = http.get("/puppet-ca/v1/certificate/#{node.certname}")
    return File.write(certificate_path(node), response.body) if response.is_a?(Net::HTTPSuccess)

    sleep 1
  end
  abort "#{node.certname}: the server did not sign the certificate. Does it autosign *.#{Fleet::DOMAIN}?"
end

def enroll(options)
  FileUtils.mkdir_p(SSL)
  key_path = File.join(SSL, 'key.pem')
  # One key for the whole fleet: it makes no difference to the server.
  File.write(key_path, OpenSSL::PKey::RSA.new(4096).to_pem, perm: 0o600) unless File.exist?(key_path)
  key = OpenSSL::PKey::RSA.new(File.read(key_path))
  ca_path = File.join(SSL, 'ca.pem')
  File.write(ca_path, ca_client(options).get('/puppet-ca/v1/certificate/ca').body) unless File.exist?(ca_path)

  queue = Queue.new
  NODES.reject { |node| File.exist?(certificate_path(node)) }.each { |node| queue << node }
  puts "Requesting #{queue.size} certificates"
  Array.new(4) do
    Thread.new do
      http = ca_client(options)
      while (node = begin; queue.pop(true); rescue ThreadError; nil; end)
        enroll_node(http, node, key)
      end
    end
  end.each(&:join)
end

# --- Load ---------------------------------------------------------------------
# Writes the requests and runs of one worker process.
class RunLog
  def initialize(dir, worker, start)
    @start = start
    @mutex = Mutex.new
    @requests = CSV.open(File.join(dir, "requests-#{worker}.csv"), 'w')
    @runs = CSV.open(File.join(dir, "runs-#{worker}.csv"), 'w')
  end

  def request(node, kind, status, seconds, bytes)
    @mutex.synchronize { @requests << [(Time.now - @start).round(3), node.index, kind, status, (seconds * 1000).round(1), bytes] }
  end

  # @param lag how late the load generator itself started the run
  def run(step, node, planned, lag, seconds, result)
    @mutex.synchronize { @runs << [planned.round(3), step, node.index, node.role, node.environment, lag&.round(3), seconds&.round(3), result] }
  end

  def close
    @mutex.synchronize { [@requests, @runs].each(&:close) }
  end
end

# The planned start of every run: [seconds from the start, fleet size, node].
def schedule(options)
  random = Random.new(1)
  length = options[:minutes] * 60
  options[:fleet].each_with_index.flat_map do |size, step|
    # With fewer nodes than the fleet has, each node runs more often, so the
    # server gets as many runs per minute as from the whole fleet.
    nodes = (options[:pattern] == 'burst') ? NODES.first(size) : NODES
    period = options[:interval] * 60 * nodes.size / size
    spread = (options[:pattern] == 'burst') ? options[:burst_seconds] : period
    nodes.flat_map do |node|
      first = random.rand * spread
      first.step(by: period, to: length).take_while { |at| at < length }.map { |at| [(step * length) + at, size, node] }
    end
  end.sort_by(&:first)
end

def work(worker, runs, options, start, tls)
  log = RunLog.new(options[:out], worker, start)
  templates = Dir[File.join(__dir__, 'facts/*.json')].to_h { |path| [File.basename(path, '.json'), JSON.parse(File.read(path))] }
  agents = {}
  running = {}
  errors = File.join(options[:out], "errors-#{worker}.log")
  runs.each do |planned, step, node|
    agents[node.index] ||= Agent.new(node, templates: templates, log: log, options: options.merge(cold: node.index <= options[:cold]),
                                           tls: tls.merge(cert: OpenSSL::X509::Certificate.new(File.read(certificate_path(node)))))
    wait = planned - (Time.now - start)
    sleep(wait) if wait.positive?
    if running[node.index]&.alive?
      # An agent doesn't start a run while the last one is still going.
      log.run(step, node, planned, nil, nil, 'skipped')
      next
    end
    lag = Time.now - start - planned
    running[node.index] = Thread.new do
      began = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      result = begin
        agents[node.index].run
        'ok'
      rescue Agent::Failure => e
        File.write(errors, "#{Time.now.utc.iso8601} #{node.certname} #{e.message}\n", mode: 'a')
        'failed'
      rescue StandardError => e
        # A fault in the benchmark itself, not an answer from the server.
        File.write(errors, "#{Time.now.utc.iso8601} #{node.certname} #{e.full_message(highlight: false)}\n", mode: 'a')
        'crashed'
      end
      log.run(step, node, planned, lag, Process.clock_gettime(Process::CLOCK_MONOTONIC) - began, result)
    end
    running[node.index].report_on_exception = true
    running[node.index][:run] = [step, node, planned, lag]
  end
  finish = Process.clock_gettime(Process::CLOCK_MONOTONIC) + options[:drain]
  running.each_value do |thread|
    next if thread.join([finish - Process.clock_gettime(Process::CLOCK_MONOTONIC), 0].max)

    log.run(*thread[:run], nil, 'unfinished')
  end
  log.close
end

def run(options)
  options[:fleet] ||= [options[:nodes]]
  abort "A burst of #{options[:fleet].max} needs that many nodes: enroll them and raise --nodes" if options[:pattern] == 'burst' && options[:fleet].max > options[:nodes]
  missing = NODES.reject { |node| File.exist?(certificate_path(node)) }
  abort "#{missing.size} nodes have no certificate: run `agents.rb enroll` first" if missing.any?
  shortest = options[:interval] * 60 * options[:nodes] / options[:fleet].max
  abort "Every node would run every #{shortest.round} s for #{options[:fleet].max} nodes: enroll more nodes and raise --nodes" if options[:pattern] == 'spread' && shortest < 3 * (options[:facts_seconds] + options[:apply_seconds])

  options[:out] ||= File.join(options[:dir], 'results', Time.now.utc.strftime('%Y%m%dT%H%M%SZ'))
  FileUtils.mkdir_p(options[:out])
  abort "#{options[:out]} already has results" if Dir[File.join(options[:out], '*.csv')].any?
  tls = { store: OpenSSL::X509::Store.new.add_file(File.join(SSL, 'ca.pem')), key: OpenSSL::PKey::RSA.new(File.read(File.join(SSL, 'key.pem'))) }
  runs = schedule(options)
  start = Time.now + 2
  File.write(File.join(options[:out], 'meta.json'), JSON.pretty_generate(options.merge(start: start.to_f)))
  puts "#{runs.size} runs in #{(options[:fleet].size * options[:minutes]).round(1)} minutes; results in #{options[:out]}"
  workers = runs.group_by { |_, _, node| node.index % options[:processes] }
  pids = workers.map { |worker, share| fork { work(worker, share, options, start, tls) } }
  failed = pids.count { |pid| !Process.wait2(pid)[1].success? }
  abort "#{failed} worker processes failed" if failed.positive?
end

(command == 'enroll') ? enroll(options) : run(options)
