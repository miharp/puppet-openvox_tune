# @summary The Prometheus server, which collects from every node
class role::monitoring {
  include profile::base
  include profile::monitoring
}
