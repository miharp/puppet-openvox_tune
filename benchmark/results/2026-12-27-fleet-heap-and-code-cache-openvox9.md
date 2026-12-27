# 2026-12-27: heap size with 7 JRubies, and the packaged settings, on OpenVox Server 9

Two questions about OpenVox Server 9.3.0:

1. A server gets 7 JRubies instead of the packaged 4. Does it matter if the
   heap stays at the packaged 2 GB?
2. Do the packaged settings fill the JVM's default code cache of 240 MB on an
   x86_64 server? On an
   [arm64 virtual machine](2026-12-17-fleet-code-cache-openvox9.md) they
   didn't.

**Yes to both.** With 7 JRubies and 2 GB, the server spent 12% to 41% of the
time paused for garbage collection, and 52 of 367 agent runs failed at the
lowest load. With 4 GB it spent 4% to 8%, and none failed at that load. With
the packaged settings, the JVM switched its compiler off after 30 minutes.

## Setup

All tests ran the [fleet benchmark](../fleet/README.md) with 1000 simulated
nodes on a Hetzner ccx33 (8 dedicated vCPUs, x86_64, 32 GB memory, AlmaLinux
10.3), with the load generator on a Hetzner cpx42. OpenVox Server and
OpenVoxDB were 9.3.0 on Java 21.0.13, with `environment_timeout` at 0, as
packaged.

| | 2 GB heap | 4 GB heap | Packaged settings |
| :-- | :-- | :-- | :-- |
| JRubies | 7 | 7 | 4 |
| Heap | 2 GB, as packaged | 4 GB | 2 GB |
| Code cache limit | 1 GB | 1 GB | 240 MB, the JVM's default |
| Load, 15 minutes each | 1000, 2000, then 3000 nodes | 1000, 2000, then 3000 nodes | 1000, 1500, then 1500 nodes |

The server was restarted before each test, and the load started right away.

## Heap size with 7 JRubies

| | 2 GB | 4 GB |
| :-- | --: | --: |
| Failed agent runs with 1000 nodes | 52 of 367 | 0 of 367 |
| Failed agent runs with 2000 nodes | 680 of 737 | 156 of 737 |
| Catalog p50 with 1000 nodes | 31.24 s | 6.09 s |
| Time paused for garbage collection with 1000, 2000 and 3000 nodes | 12%, 32%, 41% | 4%, 7%, 8% |
| Full collections in the 45 minutes | 375 | 7 |
| Heap in use after a full collection | 1.5 to 1.9 GB | 1.5 to 1.9 GB |
| puppetserver memory at the end | 5.1 GB | 7.1 GB |

The pause times and the collections come from the JVM's GC log, over each
whole step. The failed runs and the catalog times leave out the first 4 minutes
of each step.

- **2 GB:** a full collection took about 1.2 seconds. At the higher loads it
  freed about 200 MB, because the 7 JRubies kept about 1.8 GB in use. The
  server never caught up after the restart. With 1000 nodes, 2 runs failed in
  the first 5 minutes, 9 in the next and 42 in the last.
- **4 GB:** the server was slow for 5 minutes after the restart, with a
  catalog p50 of 30.5 s. In minutes 10 to 15 it was 4.2 s.
- **Neither ran out of memory**, crashed or restarted. A failed request was a
  connection that the server closed before it answered.
- **2000 and 3000 nodes overloaded the server with either heap.** Only the
  step with 1000 nodes compares response times.
- **Code cache:** with a limit of 1 GB, the half for fully optimized
  ("non-profiled") code peaked at 346 of 509 MB in both tests.

The sizing rule in `openvox_tune::tune`, 512 MB plus 512 MB for each JRuby,
gives 4 GB for 7 JRubies.

## Code cache with the packaged settings

| JRubies | Limit | Minutes | Peak use | Peak in the non-profiled half | Compiler switched off | puppetserver memory |
| --: | --: | --: | --: | --: | --: | --: |
| 4 | 240 MB | 45 | 236 MB | 117 of 117 MB | 238 times | 3.9 GB |

- The non-profiled half was within 1 MB of its limit 2.5 minutes into the
  load, and stayed there.
- The JVM switched its compiler off for the first time 29.5 minutes after the
  restart, when the other half was full too. It did so 238 times in the
  15 minutes that followed. It logs only the first time:

  ```text
  CodeHeap 'non-profiled nmethods' is full. Compiler has been disabled.
  ```

- All 1474 agent runs succeeded. With 1500 nodes, the catalog p50 of each
  5 minutes was 7.0, 9.5 and 12.3 s before the compiler was first switched
  off, and 7.2, 12.6 and 4.3 s after. This test doesn't show whether a full
  code cache slows the server down.

On the arm64 virtual machine with Java 25, the same version and settings
peaked at 97 of 117 MB in 90 minutes, and the compiler stayed on. The two
differ in architecture, Java version and hardware. These tests don't show
which of them matters. On the same type of server and the same Java version,
[8.18.0 with 7 JRubies](2026-12-16-fleet-code-cache.md) also switched its
compiler off.

## Limits

- One test per configuration.
- The load started on a freshly restarted server. The tests don't show how a
  server with 2 GB behaves if it's warm before the load arrives.
- A check of the CPU's speed, `openssl speed -multi 8 sha256`, gave 9.2, 9.5
  and 9.3 GB per second before the first test, before the third and at the
  end.
- The simulated codebase is small next to many real ones.

## Full results

The tables have a row for each step of the load, and leave out the first 4
minutes of each step. "Code cache, MB" is the highest sample. A dash means
that the server didn't answer the sampler's requests for its metrics.

### 7 JRubies, 2 GB heap

#### Agents

| Fleet | Runs/min | OK | Failed | Not started or finished | Catalog p50 | p95 | Max | Whole run p50 | Whole run p95 |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1000 | 33 | 315 | 52 | 0 | 31.24 s | 82.78 s | 93.16 s | 409 s | 502 s |
| 2000 | 67 | 44 | 680 | 13 | 47.94 s | 104.34 s | 140.96 s | 263 s | 784 s |
| 3000 | 99 | 3 | 729 | 359 | 50.64 s | 112.44 s | 161.71 s | 210 s | 376 s |

#### Server

| Fleet | CPU busy | Steal, max | JRubies in use | Waiting for one, max | Server RSS, MB | Old gen, min MB | Time in GC | Code cache, MB | OpenVoxDB queue, max |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1000 | 91 % | 0.0 % | 7.0 | 186 | 4040 | 1625 | 13 % | 477 | 2 |
| 2000 | 87 % | 0.0 % | – | – | 4978 | – | – | – | 1 |
| 3000 | 86 % | 0.0 % | – | – | 5135 | – | – | – | 1 |

### 7 JRubies, 4 GB heap

#### Agents

| Fleet | Runs/min | OK | Failed | Not started or finished | Catalog p50 | p95 | Max | Whole run p50 | Whole run p95 |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1000 | 33 | 367 | 0 | 0 | 6.09 s | 28.89 s | 41.18 s | 22 s | 93 s |
| 2000 | 67 | 581 | 156 | 0 | 21.29 s | 58.79 s | 81.67 s | 204 s | 398 s |
| 3000 | 99 | 91 | 648 | 352 | 24.88 s | 90.21 s | 117.66 s | 260 s | 474 s |

#### Server

| Fleet | CPU busy | Steal, max | JRubies in use | Waiting for one, max | Server RSS, MB | Old gen, min MB | Time in GC | Code cache, MB | OpenVoxDB queue, max |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1000 | 64 % | 0.0 % | 3.9 | 103 | 6729 | 1517 | 4.2 % | 484 | 2 |
| 2000 | 96 % | 0.0 % | 7.0 | 186 | 6993 | 1821 | 7.2 % | 529 | 1 |
| 3000 | 96 % | 0.0 % | – | – | 7113 | – | – | – | 2 |

### Packaged settings

#### Agents

| Fleet | Runs/min | OK | Failed | Not started or finished | Catalog p50 | p95 | Max | Whole run p50 | Whole run p95 |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1000 | 33 | 367 | 0 | 0 | 4.70 s | 12.92 s | 25.51 s | 22 s | 46 s |
| 1500 | 48 | 529 | 0 | 0 | 10.76 s | 32.85 s | 44.42 s | 56 s | 117 s |
| 1500 | 53 | 578 | 0 | 0 | 6.24 s | 29.43 s | 42.01 s | 32 s | 137 s |

#### Server

| Fleet | CPU busy | Steal, max | JRubies in use | Waiting for one, max | Server RSS, MB | Old gen, min MB | Time in GC | Code cache, MB | OpenVoxDB queue, max |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1000 | 54 % | 0.0 % | 2.7 | 33 | 3493 | 1055 | 4.9 % | 212 | 1 |
| 1500 | 74 % | 0.0 % | 3.6 | 105 | 3708 | 1078 | 7.1 % | 234 | 1 |
| 1500 | 64 % | 0.0 % | 3.6 | 133 | 3943 | 1169 | 6.4 % | 234 | 1 |
