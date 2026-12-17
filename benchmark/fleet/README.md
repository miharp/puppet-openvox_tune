# Fleet benchmark

Simulates a fleet of agents against an OpenVox Server and OpenVoxDB, to
answer questions such as:

- how many nodes does this server keep up with?
- what happens when every agent starts at the same time?
- what does a deployment do to a busy server?
- how do memory and the JVM code cache develop over a day?

[The other benchmark](../README.md) requests one catalog over and over, with
a fixed number of requests in flight. That compares two configurations well,
but the server does little of what it does in production. This one differs in
these ways:

| | `benchmark/` | `benchmark/fleet/` |
| :-- | :-- | :-- |
| Nodes | one | hundreds, each with a certificate, role, facts and Hiera data of its own |
| Load | a new request when the last one ends | runs start on a schedule, whether or not the server keeps up |
| Requests | catalog | all that an agent sends: plugins, catalog with facts, file metadata, report |
| Code | one environment, 3 modules | production and 4 feature environments, 22 modules, roles and profiles |
| Data | plain Hiera | 6 Hiera levels with deep merges, and secrets in eyaml |
| OpenVoxDB | stores catalogs | also facts, reports, exported resources and queries from manifests |

Results are in [../results/](../results/), in the files with `fleet` in their
name.

**Don't run this against a production server.** `build.rb` replaces the
production environment, and the load is meant to go past what the server can
take.

## How real is it?

A simulated web server and a real `puppet agent` run with the same role send
the same requests, in the same order, with the same parameters. The
simulated node waits where an agent collects facts and applies its catalog,
closes idle connections as an agent does, doesn't start a run while the last
one is still going, and obeys `Retry-After`.

What it leaves out:

- Agents don't apply anything, so manifests never see facts that a previous
  run changed.
- All nodes share a private key. Each has its own certificate.
- The facts are those of two small virtual machines, about 12 KB. Large
  hosts send more.
- The roles and the sizes of their catalogs are a guess at an average site.
  If yours differs, change the shares in `fleet.rb` and the amounts in
  `build.rb`.

## Files

| File | Runs on | What it does |
| :-- | :-- | :-- |
| `build.rb` | server | builds the environments from `environment/` |
| `sample.rb` | server | logs CPU, memory, JRubies, code cache, GC and the OpenVoxDB queue |
| `deploy.rb` | server | deploys a change during a run |
| `agents.rb` | load generator | gets the certificates, then runs the agents |
| `report.rb` | either | turns the logs into tables |
| `fleet.rb` | both | which node has which role, datacenter and environment |
| `agent.rb`, `facts/` | load generator | one simulated agent, and the facts they start from |
| `local/` | workstation | containers to try the benchmark itself |

The scripts need only the Ruby of the agent package. The facts come from
[FacterDB](https://github.com/voxpupuli/facterdb) (Apache-2.0).

## Running it

Use two hosts: a server with OpenVox Server, OpenVoxDB and r10k, and a load
generator with the agent package and at least 4 CPUs. The server has to sign
the certificates of `*.fleet.example.com` itself:

```shell
echo '*.fleet.example.com' >> /etc/puppetlabs/puppet/autosign.conf
```

Copy this directory to both hosts. On the server:

```shell
/opt/puppetlabs/puppet/bin/ruby build.rb --nodes 1000
systemctl restart puppetserver
systemd-run --unit fleet-sample --collect /opt/puppetlabs/puppet/bin/ruby "$PWD/sample.rb"
```

On the load generator:

```shell
/opt/puppetlabs/puppet/bin/ruby agents.rb enroll --server puppet.example.com --nodes 1000
/opt/puppetlabs/puppet/bin/ruby agents.rb run --server puppet.example.com --nodes 1000 --fleet 1000,2000,3000
```

Copy `/var/tmp/fleet/samples.jsonl` from the server into the results
directory that `agents.rb` printed, then:

```shell
/opt/puppetlabs/puppet/bin/ruby report.rb /var/tmp/fleet/results/<time>
```

A fleet can be larger than the number of nodes with a certificate. With
1,000 nodes and `--fleet 3000`, each node runs every 10 minutes instead of
every 30, so the server gets as many runs per minute as from 3,000 nodes.
OpenVoxDB still holds only 1,000 nodes.

## Scenarios

| Question | Options for `agents.rb run` | Also |
| :-- | :-- | :-- |
| How many nodes? | `--fleet 1000,2000,3000,4000 --minutes 10` | Compare configurations with the same list |
| Thundering herd | `--pattern burst --burst-seconds 60 --nodes 1000 --fleet 1000 --minutes 30` | With and without `max-queued-requests` |
| Deployment under load | `--fleet 2000 --minutes 30` | `deploy.rb` on the server after 10 minutes, with `--notify cache` or `reload` |
| New nodes | `--fleet 2000 --cold 50` | The first 50 nodes download every plugin |
| A day | `--fleet 2000 --minutes 1440` | `report.rb --timeline 60` |

A server keeps up with a fleet size if every run is OK, none is left over,
and catalogs don't take longer and longer. Past that point runs overlap, and
"Not started or finished" goes up.

`report.rb` says how late the load generator started its runs. If that is
more than a second, the load generator is the bottleneck, and the figures
say nothing about the server.

## Trying it on a workstation

This checks the scripts, not a server's speed, because everything shares one
machine:

```shell
cd local
docker compose up -d
docker compose exec puppet /opt/puppetlabs/puppet/bin/ruby /fleet/build.rb --nodes 100
docker compose restart puppet
docker compose exec loadgen /opt/puppetlabs/puppet/bin/ruby /fleet/agents.rb enroll --nodes 100
docker compose exec loadgen /opt/puppetlabs/puppet/bin/ruby /fleet/agents.rb run --nodes 100 --fleet 200 --minutes 5
docker compose down --volumes
```
