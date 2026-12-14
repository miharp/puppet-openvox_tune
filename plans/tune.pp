# @summary Recommend OpenVox Server tuning settings based on the official tuning guide.
#
# Implements the formulas from:
#   https://docs.openvoxproject.org/openvox-server/latest/tuning_guide.html
#
# This plan is advisory only: it inspects the CPUs and memory on each target
# and prints recommended `jruby-puppet.max-active-instances`, JVM heap, and
# `-XX:ReservedCodeCacheSize` values. It does not modify any target.
#
# CPUs and memory are gathered via this module's own `host_resources` task
# rather than the Forge `facts` module, so the module has no external
# dependencies. Inside a container they are capped by its CPU quota and
# memory limit.
#
# OpenVox Server's built-in default for max-active-instances is already
# `num-cpus - 1` (clamped to a max of 4) as a conservative, unsized default.
# This plan recommends the same `num-cpus - 1` starting point without the
# cap at 4, then lowers it until the heap and code cache fit in the memory
# left after `reserved_memory_mb`. See `openvox_tune::recommend`.
#
# Where OpenVox Server is installed, the plan also shows the current
# settings: the heap and code cache from JAVA_ARGS in the defaults file, and
# max-active-instances from conf.d (or the default it gets when unset), and
# says when they already match. It also shows environment_timeout, as the
# server resolves it from puppet.conf, and max-requests-per-instance,
# max-queued-requests and multithreaded where they are set, and points out
# an environment_timeout of 0, which makes every compile read the code again.
#
# The JVM does not start with a code cache above 2048 MB, so above 12
# instances the code cache no longer grows with the pool. The plan says so
# when it recommends that maximum.
#
# Run it against the whole deployment. A host whose CA service is disabled
# in services.d/ca.cfg is a compiler and is sized like any server. When the
# run includes a compiler, the hosts whose CA is enabled are servers with
# compilers: their compilers compile the catalogs, so they get only 1 to 4
# instances. See `openvox_tune::recommend`. The plan only knows about the
# compilers it is given as targets, so a server run on its own is sized as
# a standalone server, with a note saying so.
#
# The plan returns one hash per target with `target`, `role` (`server`,
# `compiler` or `server-with-compilers`), `cpus`, `memory-mb`,
# `other-services` (OpenVoxDB and PostgreSQL services running on the
# target), the keys `openvox_tune::recommend` returns, `current` (undef
# where OpenVox Server is not installed; otherwise `max-active-instances`,
# undef when unset, `effective-max-active-instances`, `jvm-min-heap-mb`,
# `jvm-heap-mb`, `reserved-code-cache-mb`, `memory-per-jruby-mb`, the
# heap per instance by the tuning guide's formula, `environment-timeout`, in
# seconds or `unlimited`, `max-requests-per-instance`, `max-queued-requests`
# and `multithreaded`, each undef when not known or not set), `matches-current`, and
# `hiera`, the same settings as Hiera data for the `openvox_tune` class, the
# `openvox_server` class and theforeman-puppet, under `openvox_tune`,
# `openvox_server` and `theforeman-puppet`.
#
# @param targets
#   The OpenVox Server node(s) to inspect.
#
# @param reserved_memory_mb
#   Memory to leave for the operating system and other services on each
#   target, in MB. Defaults to a quarter of the target's memory, which is
#   meant for the operating system alone; raise it when OpenVoxDB,
#   PostgreSQL or anything else large runs on the same host.
#
# @param memory_per_jruby_mb
#   Heap per JRuby instance, in MB, instead of the tuning guide's 512 MB.
#   Raise it for code with many modules or a lot of Hiera data.
#
# @param use_current_memory_per_jruby
#   Size each target with the heap per instance its current settings give,
#   `(heap - 512) / instances`, but never less than 512 MB. Keeps a per-JRuby
#   heap that was raised on purpose. Cannot be combined with
#   `memory_per_jruby_mb`.
#
# @param hiera
#   Also print the settings as Hiera data: `openvox_tune` for the
#   `openvox_tune` class, `openvox_server` for the `openvox_server` class,
#   `theforeman-puppet` for theforeman-puppet's `puppet` class. Targets given
#   the same values share one block, which lists them,
#   so that a fleet of compilers built alike can take its values from one
#   level of the hierarchy, such as their role; the plan notes when the
#   compilers in the run get different values.
#
# @example Recommend settings for a server
#   bolt plan run openvox_tune::tune --targets puppet.example.com
#
# @example Leave 6 GB for OpenVoxDB and PostgreSQL on the same host
#   bolt plan run openvox_tune::tune --targets puppet.example.com reserved_memory_mb=6144
#
# @example Keep the heap per JRuby instance the servers have now
#   bolt plan run openvox_tune::tune --targets servers use_current_memory_per_jruby=true
#
# @example Print Hiera data for the openvox_tune class
#   bolt plan run openvox_tune::tune --targets puppet.example.com hiera=openvox_tune
#
# @example Print Hiera data for servers managed by the openvox_server class
#   bolt plan run openvox_tune::tune --targets puppet.example.com hiera=openvox_server
#
# @example Print Hiera data for servers managed by theforeman-puppet
#   bolt plan run openvox_tune::tune --targets puppet.example.com hiera=theforeman-puppet
plan openvox_tune::tune(
  TargetSpec             $targets,
  Optional[Integer[0]]   $reserved_memory_mb           = undef,
  Optional[Integer[256]] $memory_per_jruby_mb          = undef,
  Boolean                $use_current_memory_per_jruby = false,
  Optional[Enum['openvox_tune', 'openvox_server', 'theforeman-puppet']] $hiera = undef,
) {
  # theforeman-puppet passes -Djruby.logger.class itself only while
  # server_jvm_extra_args is unset, so the Hiera data has to repeat it.
  $jruby_logger_arg = '-Djruby.logger.class=com.puppetlabs.jruby_utils.jruby.Slf4jLogger'

  if $memory_per_jruby_mb =~ Integer and $use_current_memory_per_jruby {
    fail_plan('Pass memory_per_jruby_mb or use_current_memory_per_jruby, not both.')
  }

  $results = run_task('openvox_tune::host_resources', $targets)

  # Compilers disable the CA service. When the run includes one, the hosts
  # with the CA enabled are the servers those compilers serve.
  $with_compilers = $results.any |$result| {
    $found = $result.value['puppetserver']
    $found =~ Hash and $found['ca_enabled'] == false
  }

  $recommendations = $results.map |$result| {
    $host = $result.value
    $server = $host['puppetserver']
    $role = if $server =~ Hash and $server['ca_enabled'] == false {
      'compiler'
    } elsif $server =~ Hash and $with_compilers {
      'server-with-compilers'
    } else {
      'server'
    }

    $current = openvox_tune::current($host)

    $memory_per_jruby = if $memory_per_jruby_mb =~ Integer {
      $memory_per_jruby_mb
    } elsif $use_current_memory_per_jruby and $current =~ Hash and $current['memory-per-jruby-mb'] =~ Integer {
      max($current['memory-per-jruby-mb'], 512)
    } else {
      512
    }

    $settings = openvox_tune::recommend(
      $host['cpus'], $host['memory_mb'], $reserved_memory_mb, $memory_per_jruby, $role,
    )

    $matches_current = $current =~ Hash and [
      $current['effective-max-active-instances'], $current['jvm-min-heap-mb'],
      $current['jvm-heap-mb'], $current['reserved-code-cache-mb'],
    ] == [
      $settings['max-active-instances'], $settings['jvm-heap-mb'],
      $settings['jvm-heap-mb'], $settings['reserved-code-cache-mb'],
    ]

    $recommendation = {
      'target'         => $result.target.name,
      'role'           => $role,
      'cpus'           => $host['cpus'],
      'memory-mb'      => $host['memory_mb'],
      'other-services' => $host['other_services'],
    } + $settings + {
      'current'         => $current,
      'matches-current' => $matches_current,
      'hiera'           => {
        'openvox_tune'      => {
          'openvox_tune::max_active_instances'   => $settings['max-active-instances'],
          'openvox_tune::heap_mb'                => $settings['jvm-heap-mb'],
          'openvox_tune::reserved_code_cache_mb' => $settings['reserved-code-cache-mb'],
        },
        'openvox_server'    => {
          'openvox_server::max_active_instances'   => $settings['max-active-instances'],
          'openvox_server::heap_mb'                => $settings['jvm-heap-mb'],
          'openvox_server::reserved_code_cache_mb' => $settings['reserved-code-cache-mb'],
        },
        'theforeman-puppet' => {
          'puppet::server_max_active_instances' => $settings['max-active-instances'],
          'puppet::server_jvm_min_heap_size'    => "${settings['jvm-heap-mb']}m",
          'puppet::server_jvm_max_heap_size'    => "${settings['jvm-heap-mb']}m",
          'puppet::server_jvm_extra_args'       => [
            $jruby_logger_arg,
            "-XX:ReservedCodeCacheSize=${settings['reserved-code-cache-mb']}m",
          ],
        },
      },
    }
    $recommendation
  }

  $recommendations.each |$r| {
    $heap = $r['jvm-heap-mb']
    $code_cache = $r['reserved-code-cache-mb']
    $needed = $heap + $code_cache
    $available = $r['available-memory-mb']
    $others = $r['other-services'].join(', ')
    $current_text = openvox_tune::describe_current($r['current'])
    $options_text = openvox_tune::describe_options($r['current'])

    out::message("# ${r['target']}: ${r['cpus']} CPU(s), ${r['memory-mb']} MB memory, ${r['reserved-memory-mb']} MB reserved")
    out::message("# Current: ${current_text}")
    if !empty($options_text) {
      out::message("# Other settings: ${options_text}")
    }
    if $r['current'] =~ Hash and $r['current']['environment-timeout'] == 0 {
      out::message(@("MSG"/L))
        # Note: environment_timeout is 0, so every catalog compile reads the environment's \
        code from disk again. Set it to unlimited in puppet.conf's [server] section and \
        flush the cache after each code deploy (DELETE /puppet-admin-api/v1/environment-cache).
        |- MSG
    }
    if $r['current'] =~ Hash and $r['current']['multithreaded'] == true {
      out::message(@("MSG"/L))
        # Note: multithreaded is on, so all instances share one JRuby; this sizing \
        assumes one JRuby per instance and overstates the heap.
        |- MSG
    }
    if $r['matches-current'] {
      out::message('# The current settings already match the recommendation.')
    }
    if $r['role'] == 'compiler' {
      out::message('# Compiler: its CA service is disabled.')
    } elsif $r['role'] == 'server-with-compilers' {
      out::message(@("MSG"/L))
        # Server with compilers: the compilers compile the catalogs, so this server \
        keeps 1 instance below 4 CPUs, 2 below 16 and 4 from 16.
        |- MSG
    } elsif $r['current'] =~ Hash {
      out::message(@("MSG"/L))
        # Standalone server: no compiler is in this run. If this server has compilers, \
        run the plan against them too; a server with compilers gets fewer instances.
        |- MSG
    }
    if $r['memory-per-jruby-mb'] != 512 {
      out::message("# Sized for ${r['memory-per-jruby-mb']} MB of heap per JRuby instance.")
    }

    if !$r['fits'] {
      out::message(@("MSG"/L))
        # Warning: one JRuby instance needs ${needed} MB of heap and code cache, \
        but only ${available} MB is left after the reserve.
        |- MSG
    } elsif $r['limited-by'] == 'memory' {
      out::message(@("MSG"/L))
        # Limited by memory: ${r['max-active-instances']} of ${r['instance-limit']} instances \
        fit in the ${available} MB left after the reserve.
        |- MSG
    }

    if $code_cache >= 2048 {
      out::message(@("MSG"/L))
        # Note: ${r['max-active-instances']} instances share a ${code_cache} MB code cache, the largest \
        the JVM starts with. If the code cache fills up, lower max-active-instances and add compilers.
        |- MSG
    }

    if !empty($r['other-services']) and $reserved_memory_mb =~ Undef {
      out::message(@("MSG"/L))
        # Note: this host also runs ${others}. The default reserve covers \
        the operating system only; set reserved_memory_mb to include other services.
        |- MSG
    }

    out::message("jruby-puppet.max-active-instances: ${r['max-active-instances']}")
    out::message("JAVA_ARGS: -Xms${heap}m -Xmx${heap}m -XX:ReservedCodeCacheSize=${code_cache}m")
    out::message('')
  }

  if $hiera =~ String {
    # Targets given the same values share one block, so that a fleet of
    # compilers built alike can take them from one level of the hierarchy.
    $groups = $recommendations.group_by |$r| { $r['hiera'][$hiera] }

    if $hiera == 'openvox_tune' {
      out::message('# Hiera for the openvox_tune class.')
    } elsif $hiera == 'openvox_server' {
      out::message('# Hiera for the openvox_server class.')
    } else {
      out::message("# Hiera for theforeman-puppet. Setting server_jvm_extra_args replaces the module's own")
      out::message("# ${jruby_logger_arg}, so it is repeated here; add any other arguments you pass.")
    }

    $compiler_sets = $groups.filter |$data, $members| { $members.any |$r| { $r['role'] == 'compiler' } }.length
    if $compiler_sets > 1 {
      out::message(@("MSG"/L))
        # Note: the compilers get ${compiler_sets} different sets of values, so one set \
        for all of them fits only some; build them alike, or give each set its own data.
        |- MSG
    }

    $groups.each |$data, $members| {
      $names = $members.map |$r| { $r['target'] }
      if $names.length == 1 {
        out::message("# For ${names[0]}:")
      } else {
        out::message("# For ${names.join(', ')} (${names.length} targets):")
      }

      if $hiera != 'theforeman-puppet' {
        $data.each |$key, $value| {
          out::message("${key}: ${value}")
        }
      } else {
        out::message("puppet::server_max_active_instances: ${data['puppet::server_max_active_instances']}")
        out::message("puppet::server_jvm_min_heap_size: ${data['puppet::server_jvm_min_heap_size']}")
        out::message("puppet::server_jvm_max_heap_size: ${data['puppet::server_jvm_max_heap_size']}")
        out::message('puppet::server_jvm_extra_args:')
        $data['puppet::server_jvm_extra_args'].each |$arg| {
          out::message("  - '${arg}'")
        }
      }
    }
  }

  return $recommendations
}
