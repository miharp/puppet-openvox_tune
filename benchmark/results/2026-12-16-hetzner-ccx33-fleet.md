# 2026-12-16: Hetzner ccx33, fleets of 500 to 5000 nodes

## Setup

- **Server:** Hetzner ccx33, 8 dedicated vCPUs, 32 GB memory, AlmaLinux 10,
  Java 21.0.13, OpenVox Server 8.18.0, with OpenVoxDB 8.18.0 and PostgreSQL
  on the same host.
- **Load generator:** Hetzner cpx42, AlmaLinux 9, on the same private network.
  It started 95% of the runs on time to within 0.1 seconds.
- **Workload:** the [fleet benchmark](../fleet/README.md): every node runs
  every 30 minutes and sends all that an agent sends. Catalogs are 0.6 to 2.2
  MB.
- **Configurations:**

| Label | JRubies | Heap | Code cache | `environment_timeout` |
|---|---:|---:|---:|---|
| `default`, the packaged settings | 4 | 2 GB | 240 MB, the JVM's default | 0 |
| `tuned`, the `openvox_tune::tune` plan's recommendation and environment caching | 7 | 4 GB | 1024 MB | unlimited |

## Summary

### How many nodes?

Catalog times and CPU use, without the first 3 minutes at each fleet size. Half
of the catalogs took less time than the p50, and 95% took less than the p95:

| Nodes | `default` p50 | p95 | CPU | `tuned` p50 | p95 | CPU |
|---:|---:|---:|---:|---:|---:|---:|
| 500 | 3.18 s | 8.09 s | 37% | not run | | |
| 1000 | 4.15 s | 10.68 s | 65% | 1.35 s | 2.81 s | 19% |
| 1500 | 4.15 s | 11.53 s | 69% | 1.31 s | 2.89 s | 25% |
| 2000 | 5.31 s | 12.33 s | 74% | 1.31 s | 3.50 s | 38% |
| 3000 | not run | | | 1.75 s | 4.73 s | 60% |
| 4000 | not run | | | 4.52 s | 9.01 s | 85% |
| 5000 | not run | | | 18.45 s | 42.94 s | 96% |

- With the recommendation, this server kept up with 4000 nodes but not with
  5000: catalogs took longer and longer, and runs started to fail.
- With the packaged settings, it kept up with 2000 nodes, the most that was
  tried. Catalogs then took four times as long as with the recommendation, and
  the CPU was twice as busy.
- The configurations differ in four settings. This doesn't show what each one
  contributes.

### 1000 agents within a minute

All with the recommendation, on a server that was already warm:

| Configuration | Runs without an error | Nodes that got a catalog | Last run done after |
|---|---:|---:|---:|
| `tuned` | 310 | 544 | about 4 minutes |
| `tuned`, again | 248 | 557 | about 4 minutes |
| `max-queued-requests: 150` | 1000 | 1000 | about 31 minutes |
| `idle-timeout-milliseconds: 600000` | 348 | 1000 | about 7 minutes |

- Without protection, the server closed connections that waited for a JRuby
  for longer than its idle timeout of 30 seconds, and almost half of the
  nodes got no catalog.
- With `max-queued-requests`, the server answered 503 with a `Retry-After`
  header when the queue was full. Agents came back later, and no run failed.
- With a longer idle timeout, every node got a catalog, but most runs had an
  error: agents couldn't open another connection within 2 minutes and gave up
  on that request.
- Ten real agents ran along with each of the last three. Without protection, 2
  of them got no catalog. With either setting, all 10 applied theirs.

### Restarts and deployments

- **Restart with 2000 nodes:** catalogs took 10 to 25 seconds (p50) for about
  4 minutes, then returned to normal, and no run failed. That was the same in
  two restarts. In three restarts on the slower server of the afternoon, it
  took about 10 minutes or longer, and 9 to 23 runs failed.
- **Restart with 3000 nodes:** the server was still overloaded after 10
  minutes, when the run ended. OpenVoxDB was empty at the start of this run,
  which adds some work.
- **Deployment with 3000 nodes**, emptying the environment cache: catalogs were
  slower for 4 to 5 minutes, at most 2.6 seconds (p50) instead of about 1.5. No
  run failed.

## Limits

- One run per configuration, except for the herd without protection. In the
  afternoon, on another server of the same type, catalogs took up to almost
  five times as long with the same settings. See
  [the code cache results](2026-12-16-fleet-code-cache.md).
- 8 to 10 minutes per fleet size, which is too short to show slow growth.
- 1000 nodes have a certificate. Larger fleets are the same nodes with more
  frequent runs, so OpenVoxDB never held more than 1000 nodes.
- `default` started right after a restart, with 500 nodes. `tuned` had been
  under load for 10 minutes.
- The roles, catalogs and facts are a guess at an average site.

## Full results

"–" means that the server didn't answer in time to be measured. The time in GC
at 5000 nodes is too low for the same reason.

### default

#### Agents

| Fleet | Runs/min | OK | Failed | Not started or finished | Catalog p50 | p95 | Max | Whole run p50 | Whole run p95 |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 500 | 14 | 70 | 0 | 0 | 3.18 s | 8.09 s | 13.03 s | 19 s | 26 s |
| 1000 | 33 | 166 | 0 | 0 | 4.15 s | 10.68 s | 25.05 s | 21 s | 35 s |
| 1500 | 57 | 287 | 0 | 0 | 4.15 s | 11.53 s | 18.21 s | 27 s | 47 s |
| 2000 | 65 | 325 | 0 | 0 | 5.31 s | 12.33 s | 15.56 s | 35 s | 49 s |

#### Server

| Fleet | CPU busy | Steal, max | JRubies in use | Waiting for one, max | Server RSS, MB | Old gen, min MB | Time in GC | Code cache, MB | OpenVoxDB queue, max |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 500 | 37 % | 0.0 % | 0.8 | 0 | 3606 | 1063 | 1.9 % | 178 | 0 |
| 1000 | 65 % | 0.0 % | 2.5 | 12 | 3677 | 1094 | 4.7 % | 205 | 1 |
| 1500 | 69 % | 0.0 % | 2.9 | 36 | 4120 | 1238 | 7.0 % | 218 | 1 |
| 2000 | 74 % | 0.0 % | 3.3 | 46 | 4340 | 1113 | 8.2 % | 228 | 1 |

### tuned

#### Agents

| Fleet | Runs/min | OK | Failed | Not started or finished | Catalog p50 | p95 | Max | Whole run p50 | Whole run p95 |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1000 | 33 | 232 | 0 | 0 | 1.35 s | 2.81 s | 3.21 s | 17 s | 18 s |
| 1500 | 47 | 332 | 0 | 0 | 1.31 s | 2.89 s | 3.70 s | 17 s | 18 s |
| 2000 | 71 | 496 | 0 | 0 | 1.31 s | 3.50 s | 5.86 s | 17 s | 19 s |
| 2500 | 84 | 588 | 0 | 0 | 1.55 s | 3.92 s | 5.48 s | 17 s | 20 s |
| 3000 | 100 | 702 | 0 | 0 | 1.75 s | 4.73 s | 7.29 s | 17 s | 23 s |

#### Server

| Fleet | CPU busy | Steal, max | JRubies in use | Waiting for one, max | Server RSS, MB | Old gen, min MB | Time in GC | Code cache, MB | OpenVoxDB queue, max |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1000 | 19 % | 0.0 % | 0.6 | 0 | 6559 | 1613 | 1.3 % | 467 | 1 |
| 1500 | 25 % | 0.0 % | 1.3 | 1 | 6607 | 1663 | 1.8 % | 500 | 1 |
| 2000 | 38 % | 0.0 % | 2.1 | 0 | 6671 | 1679 | 2.5 % | 501 | 1 |
| 2500 | 49 % | 0.0 % | 2.7 | 3 | 6754 | 1739 | 3.3 % | 517 | 1 |
| 3000 | 60 % | 0.0 % | 3.2 | 20 | 6806 | 1741 | 4.5 % | 533 | 2 |

### tuned, 4000 and 5000 nodes

#### Agents

| Fleet | Runs/min | OK | Failed | Not started or finished | Catalog p50 | p95 | Max | Whole run p50 | Whole run p95 |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 4000 | 137 | 684 | 0 | 0 | 4.52 s | 9.01 s | 12.68 s | 29 s | 38 s |
| 5000 | 170 | 809 | 40 | 0 | 18.45 s | 42.94 s | 52.89 s | 170 s | 235 s |

#### Server

| Fleet | CPU busy | Steal, max | JRubies in use | Waiting for one, max | Server RSS, MB | Old gen, min MB | Time in GC | Code cache, MB | OpenVoxDB queue, max |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 4000 | 85 % | 0.0 % | 5.6 | 62 | 6814 | 1739 | 6.0 % | 526 | 1 |
| 5000 | 96 % | 0.0 % | 7.0 | 173 | 6912 | 1800 | 1.4 % | 536 | 2 |

### tuned, deployment after 8 minutes

#### Agents

| Fleet | Runs/min | OK | Failed | Not started or finished | Catalog p50 | p95 | Max | Whole run p50 | Whole run p95 |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 3000 | 100 | 1601 | 0 | 0 | 1.65 s | 4.57 s | 8.97 s | 17 s | 22 s |

#### Server

| Fleet | CPU busy | Steal, max | JRubies in use | Waiting for one, max | Server RSS, MB | Old gen, min MB | Time in GC | Code cache, MB | OpenVoxDB queue, max |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 3000 | 60 % | 0.0 % | 3.5 | 25 | 6963 | 1765 | 4.3 % | 559 | 2 |
