# @summary A load balancer for the web servers
class role::lb {
  include profile::base
  include profile::lb
}
