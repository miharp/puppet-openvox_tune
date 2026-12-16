# frozen_string_literal: true

require 'cgi'
require 'json'
require 'net/http'
require 'openssl'
require 'securerandom'
require 'time'

# One simulated agent. `run` sends what `puppet agent` sends in one run, in the
# same order and with the same headers, and waits where an agent would collect
# facts or apply the catalog. Nothing is applied.
class Agent
  VERSION = '8.34.0'
  HEADERS = { 'X-Puppet-Version' => VERSION, 'User-Agent' => "Puppet/#{VERSION} Ruby/3.2.11-p268 (x86_64-linux)", 'Accept' => 'application/json' }.freeze
  CATALOG_ACCEPT = 'application/vnd.puppet.rich+json, application/json'
  IGNORE = 'ignore=.svn&ignore=CVS&ignore=.git&ignore=.hg'
  # The agent closes a connection that was idle for http_keepalive_timeout.
  KEEPALIVE = 4

  class Failure < StandardError
  end

  # @param node [Fleet::Node]
  # @param templates [Hash] fact templates by name
  # @param tls [Hash] :store and :key, shared by all agents, and :cert
  # @param log [#request] receives every request
  # @param options [Hash] :server, :port, :facts_seconds, :apply_seconds, :change_rate, :cold
  def initialize(node, templates:, tls:, log:, options:)
    @node = node
    @tls = tls
    @log = log
    @options = options
    @random = Random.new(node.index)
    @facts = node_facts(templates)
    @environment = "environment=#{node.environment}"
    # What the node already has on disk. nil means "not known yet": the first
    # run adopts what the server has, unless the node is new.
    @plugins = options[:cold] ? {} : nil
    @files = options[:cold] ? {} : nil
  end

  def run
    @failures = []
    uuid = SecureRandom.uuid
    get(:node, "/puppet/v3/node/#{@node.certname}?#{@environment}&configured_environment=#{@node.environment}&transaction_uuid=#{uuid}") if @plugins&.empty?
    attempt { sync_plugins }
    pause(@options[:facts_seconds])
    catalog = attempt { request_catalog(uuid) }
    if catalog
      pause(@options[:apply_seconds] * 0.5)
      attempt { fetch_files(catalog) }
      pause(@options[:apply_seconds] * 0.5)
    end
    attempt { send_report(uuid, catalog) }
    raise Failure, @failures.join('; ') if @failures.any?
  ensure
    disconnect
  end

  private

  # An agent goes on after a failed request, and still sends its report.
  def attempt
    yield
  rescue Failure => e
    @failures << e.message
    nil
  end

  # --- Requests ---------------------------------------------------------------
  def sync_plugins
    metadata = '/puppet/v3/file_metadatas'
    get(:environment, "#{metadata}/plugins?recurse=false&links=manage&checksum_type=sha256&source_permissions=ignore&#{@environment}")
    facts = get(:pluginfacts, "#{metadata}/pluginfacts?recurse=true&max_files=-1&#{IGNORE}&links=follow&checksum_type=sha256&source_permissions=use&#{@environment}")
    plugins = get(:plugins, "#{metadata}/plugins?recurse=true&max_files=-1&#{IGNORE}&links=follow&checksum_type=sha256&source_permissions=ignore&#{@environment}")
    current = checksums('pluginfacts', facts).merge(checksums('plugins', plugins))
    download(current, @plugins) if @plugins
    @plugins = current
  end

  def checksums(mount, body)
    JSON.parse(body).select { |entry| entry['type'] == 'file' }
                    .to_h { |entry| ["#{mount}/#{entry['relative_path']}", entry['checksum']['value']] }
  end

  def download(current, known)
    current.each { |path, sum| get(:file_content, "/puppet/v3/file_content/#{path}?#{@environment}", 'application/octet-stream') unless known[path] == sum }
  end

  def request_catalog(uuid)
    facts = JSON.generate('name' => @node.certname, 'values' => current_facts, 'timestamp' => Time.now.iso8601(9),
                          'expiration' => (Time.now + 1800).iso8601(9))
    body = {
      facts_format: 'application/json', facts: escape(facts), environment: @node.environment,
      configured_environment: @node.environment, check_environment: true, transaction_uuid: uuid,
      job_uuid: nil, static_catalog: true, checksum_type: 'sha256.sha384.sha512.sha224.md5',
    }.map { |key, value| "#{key}=#{escape(value.to_s)}" }.join('&')
    post = Net::HTTP::Post.new("/puppet/v3/catalog/#{@node.certname}?#{@environment}",
                               HEADERS.merge('Accept' => CATALOG_ACCEPT, 'Content-Type' => 'application/x-www-form-urlencoded'))
    post.body = body
    JSON.parse(send_request(:catalog, post))
  end

  # A catalog's `puppet:///` files. The agent asks for each one in every run.
  def fetch_files(catalog)
    current = {}
    catalog['resources'].each do |resource|
      parameters = resource['parameters']
      source = parameters && parameters['source']
      next unless resource['type'] == 'File' && source.is_a?(String) && source.start_with?('puppet:///')

      path = source.delete_prefix('puppet:///')
      query = "links=manage&checksum_type=sha256&source_permissions=ignore&#{@environment}"
      if parameters['recurse']
        entries = JSON.parse(get(:file_metadatas, "/puppet/v3/file_metadatas/#{path}?recurse=true&max_files=0&#{query}"))
        entries.each { |e| current["#{path}/#{e['relative_path']}"] = e['checksum']['value'] if e['type'] == 'file' }
      else
        current[path] = JSON.parse(get(:file_metadata, "/puppet/v3/file_metadata/#{path}?#{query}"))['checksum']['value']
      end
    end
    download(current, @files) if @files
    @files = current
  end

  def send_report(uuid, catalog)
    put = Net::HTTP::Put.new("/puppet/v3/report/#{@node.certname}?#{@environment}", HEADERS.merge('Content-Type' => 'application/json'))
    put.body = JSON.generate(report(uuid, catalog))
    send_request(:report, put)
  end

  def get(kind, path, accept = HEADERS['Accept'])
    send_request(kind, Net::HTTP::Get.new(path, HEADERS.merge('Accept' => accept)))
  end

  # Waits and tries again when the server is too busy, as the agent does.
  def send_request(kind, request)
    started = now
    loop do
      started = now
      response = connection.request(request)
      @last_used = now
      body = response.body.to_s
      @log.request(@node, kind, response.code, @last_used - started, body.bytesize)
      wait = response['Retry-After'] if response.code == '503'
      return body if response.is_a?(Net::HTTPSuccess)
      raise Failure, "#{kind} #{response.code}: #{body[0, 300]}" unless wait

      pause(Integer(wait))
    end
  rescue SystemCallError, IOError, Timeout::Error, OpenSSL::SSL::SSLError => e
    @log.request(@node, kind, e.class.name, now - started, 0)
    disconnect
    raise Failure, "#{kind} #{e.class}: #{e.message}"
  end

  # --- Connection -------------------------------------------------------------
  def connection
    disconnect if @http && now - @last_used > KEEPALIVE
    return @http if @http

    http = Net::HTTP.new(@options[:server], @options[:port])
    http.use_ssl = true
    http.cert_store = @tls[:store]
    http.cert = @tls[:cert]
    http.key = @tls[:key]
    http.open_timeout = 120
    http.read_timeout = 600
    http.keep_alive_timeout = KEEPALIVE + 1
    http.max_retries = 0
    @last_used = now
    @http = http.start
  end

  def disconnect
    @http&.finish if @http&.started?
  rescue IOError
    nil
  ensure
    @http = nil
  end

  def now
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def pause(seconds)
    sleep(seconds) if seconds.positive?
  end

  def escape(string)
    CGI.escape(string).gsub('+', '%20')
  end

  # --- Facts ------------------------------------------------------------------
  def node_facts(templates)
    # Two nodes in three run AlmaLinux, the others Debian.
    facts = Marshal.load(Marshal.dump(templates.fetch((@node.index % 3).zero? ? 'debian-12' : 'almalinux-9')))
    address = format('10.%d.%d.%d', Fleet::DATACENTERS.index(@node.datacenter) + 1, @node.index / 250, (@node.index % 250) + 1)
    mac = format('52:54:00:%02x:%02x:%02x', *[16, 8, 0].map { |shift| (@node.index >> shift) & 255 })
    hostname, domain = @node.certname.split('.', 2)
    facts['networking'].merge!('fqdn' => @node.certname, 'hostname' => hostname, 'domain' => domain, 'ip' => address, 'mac' => mac)
    primary = facts['networking']['interfaces'][facts['networking']['primary']]
    primary.merge!('ip' => address, 'mac' => mac)
    primary['bindings'].first['address'] = address
    serial = format('%08d', @node.index)
    facts['dmi']['product'].merge!('serial_number' => serial, 'uuid' => "00000000-0000-4000-8000-0000#{serial}")
    cores = [2, 4, 8, 16][@random.rand(4)]
    facts['processors'].merge!('count' => cores, 'models' => Array.new(cores) { facts['processors']['models'].first })
    facts.merge('clientcert' => @node.certname, 'clientversion' => VERSION, 'clientnoop' => false, 'implementation' => 'openvox',
                'puppetversion' => VERSION, 'aio_agent_version' => VERSION)
  end

  # The facts that differ in every run, which OpenVoxDB has to store again.
  def current_facts
    uptime = (Time.now.to_i % 8_000_000) + (@node.index * 977)
    used = 400_000_000 + @random.rand(900_000_000)
    memory = @facts['memory']['system']
    @facts.merge(
      'system_uptime' => { 'days' => uptime / 86_400, 'hours' => uptime / 3600, 'seconds' => uptime, 'uptime' => "#{uptime / 86_400} days" },
      'load_averages' => { '1m' => @random.rand.round(2), '5m' => @random.rand.round(2), '15m' => @random.rand.round(2) },
      'memory' => @facts['memory'].merge('system' => memory.merge('used_bytes' => used, 'available_bytes' => memory['total_bytes'] - used)),
    )
  end

  # --- Report -----------------------------------------------------------------
  # An agent leaves unchanged resources out of its report, so most reports hold
  # only the metrics and a few log lines.
  def report(uuid, catalog)
    time = Time.now.iso8601(9)
    total = catalog ? catalog['resources'].size : 0
    changed = (catalog && @random.rand < @options[:change_rate]) ? catalog['resources'].select { |r| r['type'] == 'File' }.sample(1 + @random.rand(3), random: @random) : []
    logs = [log_line('info', 'Puppet', "Using environment '#{@node.environment}'", time),
            log_line('info', 'Puppet', 'Retrieving pluginfacts', time), log_line('info', 'Puppet', 'Retrieving plugin', time),
            log_line('notice', 'Puppet', "Requesting catalog from #{@options[:server]}:#{@options[:port]}", time),]
    logs << log_line('err', 'Puppet', 'Could not retrieve catalog from remote server', time) unless catalog
    changed.each { |r| logs << log_line('notice', "#{path_of(r).join('/')}/content", 'content changed', time) }
    logs << log_line('notice', 'Puppet', 'Applied catalog in 12.34 seconds', time)
    {
      'host' => @node.certname, 'time' => time, 'configuration_version' => catalog ? catalog['version'] : nil,
      'transaction_uuid' => uuid, 'report_format' => 12, 'puppet_version' => VERSION,
      'status' => status(catalog, changed), 'transaction_completed' => !catalog.nil?, 'noop' => false, 'noop_pending' => false,
      'environment' => @node.environment, 'logs' => logs, 'metrics' => metrics(catalog, total, changed.size),
      'resource_statuses' => changed.to_h { |r| ["File[#{r['title']}]", resource_status(r, time)] },
      'corrective_change' => changed.any?, 'catalog_uuid' => catalog && catalog['catalog_uuid'], 'cached_catalog_status' => 'not_used',
    }
  end

  def status(catalog, changed)
    return 'failed' unless catalog

    changed.any? ? 'changed' : 'unchanged'
  end

  def log_line(level, source, message, time)
    { 'level' => level, 'message' => message, 'source' => source, 'tags' => [level], 'time' => time, 'file' => nil, 'line' => nil }
  end

  def path_of(resource)
    ['/Stage[main]', 'Profile::Base', "File[#{resource['title']}]"]
  end

  def metrics(catalog, total, changed)
    counts = { 'total' => total, 'skipped' => 0, 'failed' => 0, 'failed_to_restart' => 0, 'restarted' => 0, 'changed' => changed,
               'out_of_sync' => changed, 'scheduled' => 0, 'corrective_change' => changed, }
    types = catalog ? catalog['resources'].map { |r| r['type'].downcase }.uniq.reject { |t| t.include?('::') || t == 'class' } : []
    times = types.to_h { |type| [type, @random.rand.round(6)] }
    times.merge!('config_retrieval' => 4.2, 'plugin_sync' => 0.6, 'fact_generation' => 2.1, 'catalog_application' => 12.3, 'total' => 20.5)
    { 'resources' => counts, 'time' => times, 'changes' => { 'total' => changed }, 'events' => { 'total' => changed, 'failure' => 0, 'success' => changed } }
      .to_h { |name, values| [name, { 'name' => name, 'label' => name.capitalize, 'values' => values.map { |k, v| [k, k.tr('_', ' ').capitalize, v] } }] }
  end

  def resource_status(resource, time)
    event = { 'audited' => false, 'property' => 'content', 'previous_value' => "{sha256}#{'0' * 64}", 'desired_value' => "{sha256}#{'f' * 64}",
              'historical_value' => nil, 'message' => 'content changed', 'name' => 'content_changed', 'status' => 'success', 'time' => time,
              'redacted' => nil, 'corrective_change' => true, }
    { 'title' => resource['title'], 'file' => resource['file'], 'line' => resource['line'], 'resource' => "File[#{resource['title']}]",
      'resource_type' => 'File', 'provider_used' => 'posix', 'containment_path' => path_of(resource), 'evaluation_time' => 0.01,
      'tags' => resource['tags'] || [], 'time' => time, 'failed' => false, 'failed_to_restart' => false, 'changed' => true,
      'out_of_sync' => true, 'skipped' => false, 'change_count' => 1, 'out_of_sync_count' => 1, 'events' => [event], 'corrective_change' => true, }
  end
end
