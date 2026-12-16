# frozen_string_literal: true

# Builds the benchmark's environments on an OpenVox Server:
#
#   /opt/puppetlabs/puppet/bin/ruby build.rb --nodes 500
#
# Installs the modules from the Puppetfile with r10k, generates the Hiera data
# and the eyaml keys and secrets, and copies production to the feature
# environments. Replaces the environments it builds and leaves others alone.
require 'fileutils'
require 'openssl'
require 'optparse'
require 'yaml'
require_relative 'fleet'

options = { nodes: 500, features: 4, codedir: '/etc/puppetlabs/code/environments', r10k: 'r10k',
            keys: '/etc/puppetlabs/puppet/fleet-eyaml', force: false, }
OptionParser.new do |o|
  o.on('--nodes N', Integer, 'nodes to write Hiera data for') { |v| options[:nodes] = v }
  o.on('--features N', Integer, 'feature environments') { |v| options[:features] = v }
  o.on('--codedir DIR', 'directory for the environments') { |v| options[:codedir] = v }
  o.on('--r10k PATH', 'the r10k command') { |v| options[:r10k] = v }
  o.on('--keys DIR', 'directory for the eyaml keys') { |v| options[:keys] = v }
  o.on('--force', 'replace a production environment that this script did not build') { options[:force] = true }
end.parse!

MARKER = '.fleet-benchmark'
RANDOM = Random.new(20_261_216)

def words(count)
  Array.new(count) { %w[alpha bravo cargo delta ember flint grove haven iris jade karst lumen maple north][RANDOM.rand(14)] }.join('_')
end

def yaml(path, data)
  FileUtils.mkdir_p(File.dirname(path))
  File.write(path, data.to_yaml)
end

production = File.join(options[:codedir], 'production')
abort "#{production} was not built by this script. Move it away, or use --force to replace it." if File.exist?(production) && !File.exist?(File.join(production, MARKER)) && !options[:force]

# --- Code and modules -------------------------------------------------------
staging = File.join(options[:codedir], '..', 'fleet-staging')
FileUtils.mkdir_p(staging)
FileUtils.cp_r(File.join(__dir__, 'environment/.'), staging)
Dir.chdir(staging) do
  system(options[:r10k], 'puppetfile', 'install', '--puppetfile', 'Puppetfile', '--moduledir', 'modules', exception: true)
end

# --- Files for the file server ----------------------------------------------
files = File.join(staging, 'site-modules/profile/files')
scripts = (1..25).map { |i| format('check-%02d.sh', i) }
FileUtils.mkdir_p([File.join(files, 'scripts'), File.join(files, 'policies')])
scripts.each { |name| File.write(File.join(files, 'scripts', name), "#!/bin/sh\n# #{name}\n#{"# #{words(8)}\n" * 40}exit 0\n") }
(1..60).each { |i| File.write(File.join(files, 'policies', format('policy-%02d.json', i)), "{\"rules\": [\"#{words(60)}\"]}\n") }

# --- Secrets ----------------------------------------------------------------
FileUtils.mkdir_p(options[:keys])
key_path = File.join(options[:keys], 'private_key.pkcs7.pem')
cert_path = File.join(options[:keys], 'public_key.pkcs7.pem')
unless File.exist?(key_path)
  key = OpenSSL::PKey::RSA.new(2048)
  cert = OpenSSL::X509::Certificate.new
  cert.version = 2
  cert.serial = 1
  cert.subject = cert.issuer = OpenSSL::X509::Name.parse('/CN=fleet-benchmark')
  cert.public_key = key.public_key
  cert.not_before = Time.now - 3600
  cert.not_after = Time.now + (10 * 365 * 86_400)
  cert.sign(key, OpenSSL::Digest.new('SHA256'))
  File.write(key_path, key.to_pem, perm: 0o640)
  File.write(cert_path, cert.to_pem)
end
certificate = OpenSSL::X509::Certificate.new(File.read(cert_path))
encrypt = lambda do |plain|
  der = OpenSSL::PKCS7.encrypt([certificate], plain, OpenSSL::Cipher.new('aes-256-cbc'), OpenSSL::PKCS7::BINARY).to_der
  "ENC[PKCS7,#{[der].pack('m0')}]"
end
secret_names = (1..30).map { |i| format('secret_%02d', i) }
secrets = secret_names.to_h { |name| [name, encrypt.call(words(5))] }
data = File.join(staging, 'data')
File.write(File.join(data, 'secrets.eyaml'), {
  'profile::app::secrets' => secrets,
  'profile::db::passwords' => secrets,
}.to_yaml)

# --- Plain Hiera data -------------------------------------------------------
key_body = -> { Array.new(68) { [*'a'..'z', *'A'..'Z', *'0'..'9'][RANDOM.rand(62)] }.join }
user = lambda do |i|
  { 'uid' => (20_000 + i).to_s, 'gid' => (20_000 + i).to_s, 'comment' => "Person #{i}", 'shell' => '/bin/bash',
    'managehome' => true, 'sshkeys' => ["ssh-ed25519 #{key_body.call} person#{i}@example.com"], }
end
rule = ->(port) { { 'dport' => port, 'proto' => 'tcp', 'jump' => 'accept' } }
logrotate = ->(name) { { 'path' => "/var/log/#{name}/*.log", 'rotate' => 7, 'rotate_every' => 'day', 'compress' => true, 'missingok' => true } }

deep = { 'merge' => { 'strategy' => 'deep' } }
yaml(File.join(data, 'common.yaml'), {
       'lookup_options' => {
         '^profile::base::(users|sysctl|sudo_rules|firewall_rules|logrotate_rules|timers)$' => deep,
         '^profile::base::(packages|scripts)$' => { 'merge' => 'unique' },
         '^profile::web::sites$' => deep,
         '^profile::(app::secrets|db::passwords)$' => { 'convert_to' => 'Sensitive' },
       },
       'profile::base::users' => (1..40).to_h { |i| ["person#{i}", user.call(i)] },
       'profile::base::sysctl' => (1..25).to_h { |i| ["net.fleet.option_#{i}", (i * 8).to_s] },
       'profile::base::sudo_rules' => (1..12).to_h { |i| ["team#{i}", { 'priority' => 10 + i, 'content' => "%team#{i} ALL=(ALL) NOPASSWD: /usr/bin/systemctl restart svc#{i}" }] },
       'profile::base::firewall_rules' => (1..15).to_h { |i| [format('%03d allow common %d', 100 + i, i), rule.call(9000 + i)] },
       'profile::base::logrotate_rules' => (1..15).to_h { |i| ["common#{i}", logrotate.call("common#{i}")] },
       'profile::base::timers' => (1..10).to_h { |i| ["fleet-job#{i}", { 'calendar' => 'hourly', 'command' => "/opt/fleet/#{scripts[i]}" }] },
       'profile::base::packages' => %w[bash-completion curl jq lsof rsync strace tcpdump tmux unzip vim-common wget zip],
       'profile::base::scripts' => scripts.first(15),
       'profile::base::ntp_servers' => (1..4).map { |i| "ntp#{i}.example.com" },
       'profile::base::sshd_options' => { 'PermitRootLogin' => 'no', 'PasswordAuthentication' => 'no', 'X11Forwarding' => 'no', 'MaxAuthTries' => 3 },
     })
yaml(File.join(data, 'os/RedHat.yaml'), { 'profile::base::packages' => %w[policycoreutils-python-utils dnf-utils setools-console] })
yaml(File.join(data, 'os/Debian.yaml'), { 'profile::base::packages' => %w[apt-transport-https debconf-utils needrestart] })

Fleet::DATACENTERS.each_with_index do |name, n|
  yaml(File.join(data, "datacenter/#{name}.yaml"), {
         'profile::base::ntp_servers' => (1..3).map { |i| "ntp#{i}.#{name}.example.com" },
         'profile::base::sysctl' => (1..5).to_h { |i| ["net.#{name}.option_#{i}", i.to_s] },
         'profile::base::firewall_rules' => (1..5).to_h { |i| [format('%03d allow %s %d', 200 + i, name, i), rule.call(9100 + (n * 10) + i)] },
         'profile::lb::virtual_ip' => "10.#{n + 1}.255.10",
       })
end

site = lambda do |name|
  { 'locations' => (1..4).to_h { |i| ["/app#{i}", { 'proxy' => "http://backend#{i}", 'proxy_set_header' => ['Host $host', 'X-Real-IP $remote_addr'] }] }
                         .merge('/static' => { 'www_root' => "/var/www/#{name}/static", 'expires' => '30d' }) }
end
upstreams = (1..4).to_h { |i| ["backend#{i}", { 'members' => (1..3).to_h { |m| ["backend#{i}-#{m}", { 'server' => "10.0.#{i}.#{m}", 'port' => 8080 }] } }] }
roles = {
  'web' => {
    'profile::web::sites' => (1..25).to_h { |i| ["site#{i}.example.com", site.call("site#{i}")] },
    'profile::web::upstreams' => upstreams,
    'profile::base::firewall_rules' => { '300 allow http' => rule.call(80), '301 allow https' => rule.call(443) },
  },
  'app' => {
    'profile::web::sites' => (1..3).to_h { |i| ["internal#{i}.example.com", site.call("internal#{i}")] },
    'profile::web::upstreams' => upstreams,
    'profile::app::services' => (1..12).to_h do |i|
      ["service#{i}", { 'memory' => "#{256 * ((i % 4) + 1)}M", 'secret' => secret_names[i],
                        'settings' => (1..6).to_h { |s| ["section#{s}", (1..10).to_h { |k| ["key#{k}", words(3)] }] }, },]
    end,
  },
  'db' => {
    'profile::db::settings' => { 'max_connections' => '300', 'shared_buffers' => '4GB', 'work_mem' => '16MB', 'wal_level' => 'replica',
                                 'log_min_duration_statement' => '500', 'effective_cache_size' => '12GB', },
    'profile::db::databases' => (1..12).to_h { |i| ["database#{i}", { 'password' => secret_names[i], 'networks' => (1..3).map { |n| "10.#{n}.0.0/16" } }] },
  },
  'cache' => { 'profile::cache::instances' => (1..6).to_h { |i| ["cache#{i}", { 'port' => 6379 + i, 'maxmemory' => '1gb', 'maxmemory_policy' => 'allkeys-lru' }] } },
  'lb' => { 'profile::lb::frontends' => (1..8).to_h { |i| ["frontend#{i}", { 'ipaddress' => '*', 'ports' => (8000 + i).to_s, 'options' => { 'option' => ['httplog'] } }] } },
}
roles.each do |role, values|
  # A few settings per role on top of the role's own class parameters.
  values['profile::base::users'] = (1..5).to_h { |i| ["#{role}#{i}", user.call(1000 + (role.sum % 900) + i)] }
  values['profile::base::logrotate_rules'] = (1..5).to_h { |i| ["#{role}#{i}", logrotate.call("#{role}#{i}")] }
  yaml(File.join(data, "role/#{role}.yaml"), values)
end

# Three nodes in ten have data of their own.
Fleet.nodes(options[:nodes]).each do |node|
  next unless (node.index % 10) < 3

  yaml(File.join(data, "nodes/#{node.certname}.yaml"), {
         'profile::base::users' => { "owner#{node.index}" => user.call(30_000 + node.index) },
         'profile::base::sysctl' => { 'net.fleet.option_1' => node.index.to_s },
         'profile::base::firewall_rules' => { '400 allow own port' => rule.call(10_000 + node.index) },
       })
end
File.write(File.join(staging, MARKER), "Built #{Time.now} for #{options[:nodes]} nodes\n")

# --- Environments -----------------------------------------------------------
publish = lambda do |name|
  target = File.join(options[:codedir], name)
  FileUtils.rm_rf(target)
  FileUtils.cp_r(staging, target)
  target
end
publish.call('production')
(1..options[:features]).each do |i|
  target = publish.call("feature_#{i}")
  # Each branch changes some code, as a real one does.
  base = File.join(target, 'site-modules/profile/manifests/base.pp')
  File.write(base, File.read(base).sub("  stdlib::ensure_packages($packages)\n", "  stdlib::ensure_packages($packages)\n\n  file { '/etc/feature_#{i}':\n    ensure => file,\n  }\n"))
end
FileUtils.rm_rf(staging)
# The server runs as puppet; a container may already be that user.
FileUtils.chown_R('puppet', 'puppet', [options[:keys], production, *(1..options[:features]).map { |i| File.join(options[:codedir], "feature_#{i}") }]) if Process.uid.zero?
puts "Built production and #{options[:features]} feature environments in #{options[:codedir]}"
