# frozen_string_literal: true

# Deploys a change to an environment while the benchmark runs, as r10k does:
# it changes files in place, then tells the server to read the code again.
#
#   /opt/puppetlabs/puppet/bin/ruby deploy.rb --notify cache
#
# Changes a manifest, a file on the file server, Hiera data and a plugin, which
# every agent then downloads.
require 'fileutils'
require 'net/http'
require 'openssl'
require 'optparse'
require 'socket'
require 'yaml'

options = { environment: 'production', codedir: '/etc/puppetlabs/code/environments', notify: 'cache',
            certname: Socket.gethostname, server: nil, ssl: '/etc/puppetlabs/puppet/ssl', }
OptionParser.new do |o|
  o.on('--environment NAME') { |v| options[:environment] = v }
  o.on('--codedir DIR') { |v| options[:codedir] = v }
  o.on('--notify HOW', %w[cache reload none], 'empty the environment cache, reload the service, or neither (cache)') { |v| options[:notify] = v }
  o.on('--certname NAME', "this host's certificate (its host name)") { |v| options[:certname] = v }
  o.on('--server NAME', 'the OpenVox Server (--certname)') { |v| options[:server] = v }
  o.on('--ssl DIR', 'ssldir with the certificate') { |v| options[:ssl] = v }
end.parse!

root = File.join(options[:codedir], options[:environment])
abort "#{root} was not built by build.rb" unless File.exist?(File.join(root, '.fleet-benchmark'))
profile = File.join(root, 'site-modules/profile')
release = Time.now.to_i

base = File.join(profile, 'manifests/base.pp')
manifest = File.read(base).sub(%r{\n# Release \d+\n\z}, "\n")
File.write(base, "#{manifest}\n# Release #{release}\n")
File.write(File.join(profile, 'files/scripts/check-01.sh'), "#!/bin/sh\n# Release #{release}\nexit 0\n")
facts = File.join(profile, 'lib/facter')
FileUtils.mkdir_p(facts)
File.write(File.join(facts, 'fleet_release.rb'), "Facter.add(:fleet_release) { setcode { #{release} } }\n")
common = File.join(root, 'data/common.yaml')
data = YAML.safe_load_file(common, aliases: true)
data['profile::base::sysctl']['net.fleet.release'] = release.to_s
File.write(common, data.to_yaml)

case options[:notify]
when 'reload'
  system('systemctl', 'reload', 'puppetserver', exception: true)
when 'cache'
  http = Net::HTTP.new(options[:server] || options[:certname], 8140)
  http.use_ssl = true
  http.ca_file = File.join(options[:ssl], 'certs/ca.pem')
  http.cert = OpenSSL::X509::Certificate.new(File.read(File.join(options[:ssl], 'certs', "#{options[:certname]}.pem")))
  http.key = OpenSSL::PKey.read(File.read(File.join(options[:ssl], 'private_keys', "#{options[:certname]}.pem")))
  response = http.delete("/puppet-admin-api/v1/environment-cache?environment=#{options[:environment]}")
  abort "The server refused to empty its cache: #{response.code} #{response.body}" unless response.is_a?(Net::HTTPSuccess)
end
puts "#{Time.now.to_f.round(3)} deployed release #{release} to #{options[:environment]} (#{options[:notify]})"
