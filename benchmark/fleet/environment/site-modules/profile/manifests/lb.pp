# @summary HAProxy in front of every web server in this datacenter.
# @param frontends passed to haproxy::frontend
# @param virtual_ip the address that keepalived moves between load balancers
class profile::lb (
  Hash[String[1], Hash] $frontends,
  Stdlib::IP::Address $virtual_ip,
) {
  include haproxy

  $pool = "web_${trusted.dig('extensions', 'pp_datacenter')}"
  haproxy::listen { $pool:
    collect_exported => false,
    ipaddress        => '*',
    ports            => '80',
    options          => { 'option' => ['httplog'], 'balance' => 'roundrobin' },
  }
  Haproxy::Balancermember <<| listening_service == $pool |>>

  $frontends.each |$name, $frontend| {
    haproxy::frontend { $name:
      * => $frontend,
    }
  }

  include keepalived
  keepalived::vrrp::instance { 'VI_1':
    interface         => $facts['networking']['primary'],
    state             => 'BACKUP',
    virtual_router_id => 50,
    priority          => 100,
    virtual_ipaddress => $virtual_ip,
  }
}
