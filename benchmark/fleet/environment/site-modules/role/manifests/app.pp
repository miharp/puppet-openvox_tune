# @summary An application server
class role::app {
  include profile::base
  include profile::app
  include profile::web
}
