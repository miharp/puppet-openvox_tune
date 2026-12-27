# 2026-12-16: code cache limits of 240, 512 and 1024 MB

What does a JVM with its default code cache of 240 MB do under the load of a
fleet, with the packaged 4 JRubies and with 7?

These tests ran OpenVox Server 8.x. For 9.3.0, 240 MB was enough on an
[arm64 virtual machine with Java 25](2026-12-17-fleet-code-cache-openvox9.md),
but not on an
[x86_64 server with Java 21](2026-12-27-fleet-heap-and-code-cache-openvox9.md).

## Setup

All tests ran the [fleet benchmark](../fleet/README.md) for 30 minutes after a
restart of the server, at two fleet sizes of 15 minutes each.

| | 4 JRubies | 7 JRubies |
|---|---|---|
| Host | AlmaLinux 9.7 virtual machine on a Mac, 8 vCPUs (arm64), 8 GB memory | Hetzner ccx33, 8 dedicated vCPUs (x86_64), 32 GB memory, AlmaLinux 10 |
| Load generator | on the same virtual machine | Hetzner cpx42 |
| OpenVox Server and OpenVoxDB | 8.19.0 | 8.18.0 |
| Java | 17, the package's choice on EL 9, and 21 | 21.0.13 |
| Heap | 2 GB, as packaged | 4 GB |
| `environment_timeout` | 0, as packaged | unlimited |
| Fleet | 1000, then 1500 nodes | 2000, then 3000 nodes |

With 4 JRubies, only the code cache limit and the Java version differ from the
packaged settings. 7 JRubies and a 4 GB heap are what the
`openvox_tune::tune` plan recommends for that server, with a 1024 MB code
cache.

## Summary

The JVM splits most of the code cache into two halves, one of them for fully
optimized ("non-profiled") code. That half fills first:

| JRubies | Java | Limit | Peak use | Peak in the non-profiled half | Compiler switched off | puppetserver memory |
|---:|---:|---:|---:|---:|---:|---:|
| 4 | 17 | 240 MB | 227 MB | 117 of 117 MB | never | 3.5 GB |
| 4 | 21 | 240 MB | 235 MB | 117 of 117 MB | never | 3.6 GB |
| 4 | 17 | 512 MB | 410 MB | 253 of 253 MB | never | 3.9 GB |
| 7 | 21 | 240 MB | 236 MB | 117 of 117 MB | 133 times | 6.8 GB |
| 7 | 21 | 1024 MB | 532 MB | 282 of 509 MB | never | 6.8 GB |

- **7 JRubies at 240 MB:** the JVM switched its compiler off for the first time
  12.7 minutes after the restart, and 133 times by the end. It logs only the
  first time:

  ```text
  CodeHeap 'non-profiled nmethods' is full. Compiler has been disabled.
  ```

- **4 JRubies at 240 MB:** the JVM never switched its compiler off, but the
  cache was full or nearly so. With Java 17, the non-profiled half was within 1
  MB of its limit after 1.5 minutes, and in 169 of 179 samples. With Java 21,
  it was in 28 of 178. The JVM can discard compiled code to make room, and use
  did go down at times.
- **4 JRubies at 512 MB:** the same load used 410 MB when it could. 512 MB isn't
  generous: use was still growing slowly at the end, and the non-profiled half
  reached its limit after 24 minutes.
- **7 JRubies at 1024 MB:** use was also still growing at the end.

## Is it slower?

**These tests don't answer that.** On the Hetzner server, runs with the same
settings differed more than 240 and 1024 MB did. All with 7 JRubies and 3000
nodes. Half of the catalogs took less time than the p50; in the full results,
95% took less than the p95:

| Code cache | When | CPU | Catalog p50 |
|---:|---|---:|---:|
| 1024 MB | in the morning, [another server of the same type](2026-12-16-hetzner-ccx33-fleet.md) | 60% | 1.75 s |
| 240 MB | 20 to 30 minutes after a restart | 89% | 7.94 s |
| 1024 MB | 20 to 30 minutes after a restart | 91% | 8.36 s |
| 1024 MB | the same server process, a few minutes later | 75% | 2.74 s |

The work was the same, GC took a normal share of the time, and there was no CPU
steal. The speed of the physical host probably changed, but nothing here proves
that. A comparison needs several short runs that alternate between the
settings, with a measure of the CPU's speed around each.

The runs on the Mac can't show it either: one run each, on a machine that was
doing other things.

## Limits

- One run of 30 minutes per configuration. The code cache keeps growing for
  longer than that.
- The two groups differ in hardware, Java version, OpenVox version, heap,
  environment caching and fleet size, so they don't show what the number of
  JRubies does by itself.
- With Java 17, `jcmd` couldn't connect to the server. "Never" means that the
  JVM didn't log the message above, and the peaks are the highest of the
  samples taken every 10 seconds. With Java 21, both come from
  `jcmd <PID> Compiler.codecache`.

## Full results

The tables leave out the first 4 minutes at each fleet size with 4 JRubies, and
the first 5 with 7. "Code cache, MB" is the highest sample.

### 4 JRubies, 240 MB, Java 17

#### Agents

| Fleet | Runs/min | OK | Failed | Not started or finished | Catalog p50 | p95 | Max | Whole run p50 | Whole run p95 |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1000 | 33 | 367 | 0 | 0 | 2.97 s | 5.42 s | 6.78 s | 19 s | 23 s |
| 1500 | 48 | 529 | 0 | 0 | 4.81 s | 20.23 s | 27.57 s | 26 s | 78 s |

#### Server

| Fleet | CPU busy | Steal, max | JRubies in use | Waiting for one, max | Server RSS, MB | Old gen, min MB | Time in GC | Code cache, MB | OpenVoxDB queue, max |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1000 | 47 % | 0.0 % | 1.8 | 4 | 3462 | 1113 | 4.8 % | 227 | 1 |
| 1500 | 72 % | 0.0 % | 3.1 | 69 | 3499 | 1282 | 6.9 % | 218 | 1 |

### 4 JRubies, 240 MB, Java 21

#### Agents

| Fleet | Runs/min | OK | Failed | Not started or finished | Catalog p50 | p95 | Max | Whole run p50 | Whole run p95 |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1000 | 33 | 367 | 0 | 0 | 3.27 s | 7.58 s | 14.98 s | 19 s | 31 s |
| 1500 | 48 | 529 | 0 | 0 | 3.88 s | 11.80 s | 20.15 s | 23 s | 53 s |

#### Server

| Fleet | CPU busy | Steal, max | JRubies in use | Waiting for one, max | Server RSS, MB | Old gen, min MB | Time in GC | Code cache, MB | OpenVoxDB queue, max |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1000 | 52 % | 0.0 % | 2.0 | 19 | 3535 | 1077 | 5.7 % | 198 | 1 |
| 1500 | 64 % | 0.0 % | 2.8 | 45 | 3557 | 1123 | 6.9 % | 216 | 3 |

### 4 JRubies, 512 MB, Java 17

#### Agents

| Fleet | Runs/min | OK | Failed | Not started or finished | Catalog p50 | p95 | Max | Whole run p50 | Whole run p95 |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1000 | 33 | 367 | 0 | 0 | 2.89 s | 5.50 s | 6.95 s | 19 s | 23 s |
| 1500 | 48 | 529 | 0 | 0 | 3.31 s | 23.55 s | 31.47 s | 21 s | 92 s |

#### Server

| Fleet | CPU busy | Steal, max | JRubies in use | Waiting for one, max | Server RSS, MB | Old gen, min MB | Time in GC | Code cache, MB | OpenVoxDB queue, max |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1000 | 43 % | 0.0 % | 1.7 | 5 | 3879 | 1147 | 4.5 % | 397 | 2 |
| 1500 | 59 % | 0.0 % | 2.6 | 82 | 3941 | 1308 | 6.8 % | 410 | 1 |

### 7 JRubies, 240 MB

#### Agents

| Fleet | Runs/min | OK | Failed | Not started or finished | Catalog p50 | p95 | Max | Whole run p50 | Whole run p95 |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 2000 | 67 | 671 | 0 | 0 | 4.63 s | 18.81 s | 49.06 s | 21 s | 132 s |
| 3000 | 100 | 1000 | 0 | 0 | 7.94 s | 20.50 s | 29.14 s | 51 s | 76 s |

#### Server

| Fleet | CPU busy | Steal, max | JRubies in use | Waiting for one, max | Server RSS, MB | Old gen, min MB | Time in GC | Code cache, MB | OpenVoxDB queue, max |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 2000 | 79 % | 0.0 % | 4.4 | 182 | 6386 | 1492 | 2.2 % | 234 | 1 |
| 3000 | 89 % | 0.0 % | 6.1 | 123 | 6761 | 1569 | 4.4 % | 231 | 2 |

### 7 JRubies, 1024 MB

#### Agents

| Fleet | Runs/min | OK | Failed | Not started or finished | Catalog p50 | p95 | Max | Whole run p50 | Whole run p95 |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 2000 | 67 | 671 | 0 | 0 | 8.81 s | 31.99 s | 54.48 s | 53 s | 211 s |
| 3000 | 100 | 1000 | 0 | 0 | 8.36 s | 23.26 s | 33.35 s | 54 s | 85 s |

#### Server

| Fleet | CPU busy | Steal, max | JRubies in use | Waiting for one, max | Server RSS, MB | Old gen, min MB | Time in GC | Code cache, MB | OpenVoxDB queue, max |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 2000 | 83 % | 0.0 % | 4.5 | 182 | 6535 | 1579 | 2.1 % | 456 | 3 |
| 3000 | 91 % | 0.0 % | 6.4 | 147 | 6755 | 1600 | 5.3 % | 516 | 3 |

### 7 JRubies, 1024 MB, a few minutes later

#### Agents

| Fleet | Runs/min | OK | Failed | Not started or finished | Catalog p50 | p95 | Max | Whole run p50 | Whole run p95 |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 3000 | 103 | 310 | 0 | 0 | 2.74 s | 6.40 s | 8.23 s | 20 s | 27 s |

#### Server

| Fleet | CPU busy | Steal, max | JRubies in use | Waiting for one, max | Server RSS, MB | Old gen, min MB | Time in GC | Code cache, MB | OpenVoxDB queue, max |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 3000 | 75 % | 0.0 % | 4.6 | 32 | 6831 | 1685 | 4.8 % | 524 | 1 |
