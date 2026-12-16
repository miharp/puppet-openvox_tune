# @summary PostgreSQL with databases and roles from Hiera.
# @param databases databases, with the name of a password and the networks that may connect
# @param passwords secrets by name, from eyaml
# @param settings postgresql.conf settings
class profile::db (
  Hash[String[1], Hash] $databases,
  Sensitive[Hash[String[1], String[1]]] $passwords,
  Hash[String[1], String[1]] $settings,
) {
  class { 'postgresql::server':
    listen_addresses => '*',
  }

  $settings.each |$key, $value| {
    postgresql::server::config_entry { $key:
      value => $value,
    }
  }

  $databases.each |$name, $database| {
    postgresql::server::db { $name:
      user     => $name,
      password => postgresql::postgresql_password($name, $passwords.unwrap[$database['password']]),
    }
    $database['networks'].each |$index, $network| {
      postgresql::server::pg_hba_rule { "${name}-${index}":
        type        => 'host',
        database    => $name,
        user        => $name,
        address     => $network,
        auth_method => 'scram-sha-256',
      }
    }
  }
}
