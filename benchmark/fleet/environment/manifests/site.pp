# The role comes from the certificate, as the OpenVox docs recommend.
$role = $trusted.dig('extensions', 'pp_role')

node default {
  if $role =~ /\A(app|cache|db|lb|monitoring|web)\z/ {
    include "role::${role}"
  } else {
    include role::base
  }
}
