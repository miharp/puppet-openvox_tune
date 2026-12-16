# @summary What every node gets: accounts, ssh, sudo, time, logs, firewall,
#   agent files and a metrics exporter.
# @param users accounts, passed to accounts::user
# @param sysctl kernel settings
# @param sudo_rules passed to sudo::conf
# @param firewall_rules passed to firewall
# @param logrotate_rules passed to logrotate::rule
# @param timers systemd timers, with a calendar and a command
# @param packages packages to install
# @param scripts files to copy from the file server
# @param ntp_servers time servers
# @param sshd_options options for sshd_config
class profile::base (
  Hash[String[1], Hash] $users,
  Hash[String[1], String[1]] $sysctl,
  Hash[String[1], Hash] $sudo_rules,
  Hash[String[1], Hash] $firewall_rules,
  Hash[String[1], Hash] $logrotate_rules,
  Hash[String[1], Hash] $timers,
  Array[String[1]] $packages,
  Array[String[1]] $scripts,
  Array[Stdlib::Host] $ntp_servers,
  Hash $sshd_options,
) {
  stdlib::ensure_packages($packages)

  class { 'chrony':
    servers => $ntp_servers,
  }

  class { 'ssh::server':
    options              => $sshd_options,
    storeconfigs_enabled => false,
  }

  class { 'sudo':
    purge               => false,
    config_file_replace => false,
  }
  $sudo_rules.each |$name, $rule| {
    sudo::conf { $name:
      * => $rule,
    }
  }

  $users.each |$name, $user| {
    accounts::user { $name:
      * => $user,
    }
  }

  $sysctl.each |$key, $value| {
    file { "/etc/sysctl.d/60-${key}.conf":
      ensure  => file,
      mode    => '0644',
      content => "# Managed by OpenVox\n${key} = ${value}\n",
    }
  }

  include firewall
  $firewall_rules.each |$name, $rule| {
    firewall { $name:
      * => $rule,
    }
  }

  include logrotate
  $logrotate_rules.each |$name, $rule| {
    logrotate::rule { $name:
      * => $rule,
    }
  }

  $timers.each |$name, $timer| {
    systemd::timer { "${name}.timer":
      timer_content   => epp('profile/timer.epp', { 'name' => $name, 'calendar' => $timer['calendar'] }),
      service_content => epp('profile/oneshot.epp', { 'name' => $name, 'command' => $timer['command'] }),
      active          => true,
      enable          => true,
    }
  }

  # Served by the file server, so an agent asks about each one in every run.
  file { '/opt/fleet':
    ensure => directory,
  }
  $scripts.each |$script| {
    file { "/opt/fleet/${script}":
      ensure => file,
      mode   => '0755',
      source => "puppet:///modules/profile/scripts/${script}",
    }
  }
  file { '/opt/fleet/policies':
    ensure  => directory,
    recurse => true,
    purge   => true,
    source  => 'puppet:///modules/profile/policies',
  }

  file { '/etc/motd':
    ensure  => file,
    content => epp('profile/motd.epp', {
      'role'       => $trusted.dig('extensions', 'pp_role'),
      'datacenter' => $trusted.dig('extensions', 'pp_datacenter'),
    }),
  }

  class { 'prometheus::node_exporter':
    collectors_enable => ['systemd', 'processes'],
  }
  @@prometheus::scrape_job { "node_${trusted['certname']}":
    job_name => 'node',
    targets  => ["${trusted['certname']}:9100"],
    labels   => {
      'role'       => String($trusted.dig('extensions', 'pp_role')),
      'datacenter' => String($trusted.dig('extensions', 'pp_datacenter')),
    },
  }
}
