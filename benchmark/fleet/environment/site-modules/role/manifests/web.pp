# @summary A web server behind the load balancers
class role::web {
  include profile::base
  include profile::web
}
