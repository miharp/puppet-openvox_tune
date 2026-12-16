# @summary Prometheus, which collects a scrape job exported by every node.
class profile::monitoring {
  class { 'prometheus::server':
    collect_scrape_jobs => [{ 'job_name' => 'node' }],
    collect_tag         => undef,
    version             => '3.8.0',
  }
}
