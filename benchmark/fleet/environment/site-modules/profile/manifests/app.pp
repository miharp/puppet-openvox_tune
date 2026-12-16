# @summary Application services, with secrets and the database host looked up
#   in OpenVoxDB.
# @param services systemd services, with the sections of their configuration file
# @param secrets secrets by name, from eyaml
class profile::app (
  Hash[String[1], Hash] $services,
  Sensitive[Hash[String[1], String[1]]] $secrets,
) {
  $databases = puppetdb_query('inventory[certname] { trusted.extensions.pp_role = "db" order by certname limit 5 }')
  $database_host = $databases.empty ? {
    true    => 'localhost',
    default => $databases[0]['certname'],
  }

  $services.each |$name, $service| {
    $secret = $secrets.unwrap[$service['secret']]

    concat { "/etc/${name}.conf":
      ensure => present,
      mode   => '0640',
    }
    $service['settings'].each |$section, $settings| {
      concat::fragment { "${name}-${section}":
        target  => "/etc/${name}.conf",
        content => epp('profile/section.epp', { 'section' => $section, 'settings' => $settings }),
      }
    }
    concat::fragment { "${name}-database":
      target  => "/etc/${name}.conf",
      order   => '99',
      content => Sensitive("[database]\nhost = ${database_host}\npassword = ${secret}\n"),
    }

    systemd::unit_file { "${name}.service":
      content   => epp('profile/service.epp', { 'name' => $name, 'memory' => $service['memory'] }),
      enable    => true,
      active    => true,
      subscribe => Concat["/etc/${name}.conf"],
    }
  }
}
