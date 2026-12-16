# @summary nginx with the sites from Hiera, registered with the load balancers.
# @param sites virtual hosts, with their locations
# @param upstreams passed to nginx::resource::upstream
class profile::web (
  Hash[String[1], Hash] $sites,
  Hash[String[1], Hash] $upstreams = {},
) {
  class { 'nginx':
    server_purge => true,
  }

  $upstreams.each |$name, $upstream| {
    nginx::resource::upstream { $name:
      * => $upstream,
    }
  }

  $sites.each |$name, $site| {
    nginx::resource::server { $name:
      server_name => [$name, "www.${name}"],
      listen_port => 80,
      www_root    => "/var/www/${name}",
      access_log  => "/var/log/nginx/${name}.access.log",
    }
    $site.get('locations', {}).each |$path, $options| {
      nginx::resource::location { "${name}${path}":
        server   => $name,
        location => $path,
        *        => $options,
      }
    }
    file { "/var/www/${name}":
      ensure => directory,
    }
    logrotate::rule { "nginx-${name}":
      path         => "/var/log/nginx/${name}.*.log",
      rotate       => 14,
      rotate_every => 'day',
      compress     => true,
      missingok    => true,
    }
  }

  @@haproxy::balancermember { "web_${trusted['certname']}":
    listening_service => "web_${trusted.dig('extensions', 'pp_datacenter')}",
    server_names      => $trusted['certname'],
    ipaddresses       => $facts['networking']['ip'],
    ports             => '80',
    options           => 'check',
  }
}
