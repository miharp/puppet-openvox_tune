# @summary Several Redis instances on one host.
# @param instances passed to redis::instance
class profile::cache (
  Hash[String[1], Hash] $instances,
) {
  class { 'redis':
    default_install => false,
    service_enable  => false,
    service_ensure  => 'stopped',
  }
  $instances.each |$name, $instance| {
    redis::instance { $name:
      * => $instance,
    }
  }
}
