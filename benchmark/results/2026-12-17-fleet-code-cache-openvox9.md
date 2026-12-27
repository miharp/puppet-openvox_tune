# 2026-12-17: code cache limits of 240 and 512 MB on OpenVox Server 9

Does OpenVox Server 9 need more than the JVM's default code cache of 240 MB?
The [tests on 8.x](2026-12-16-fleet-code-cache.md) filled it, with the packaged
4 JRubies and with 7.

**On this virtual machine, with the packaged settings, no.** After 90 minutes
of load, the server kept about as much optimized code with 240 MB as with
512 MB. With 7 JRubies, that part of the cache did fill up.

A [later test](2026-12-27-fleet-heap-and-code-cache-openvox9.md) on an x86_64
server with Java 21 gave a different answer: with the packaged settings, the
JVM switched its compiler off after 30 minutes.

## Setup

All tests ran the [fleet benchmark](../fleet/README.md) on one AlmaLinux 9.7
virtual machine on a Mac, with 8 vCPUs (arm64) and 10 GB of memory. The load
generator ran on the same machine.

| | 4 JRubies | 7 JRubies |
| :-- | :-- | :-- |
| OpenVox Server and OpenVoxDB | 9.3.0 | 9.3.0 |
| Java | 25.0.5.1 | 25.0.5.1 |
| Heap | 2 GB, as packaged | 3.5 GB |
| `environment_timeout` | 0, as packaged | unlimited |
| Code cache limit | 240 MB, then 512 MB | 240 MB |
| Load | 1000 nodes for 15 minutes, then 1500 for 75 | 1000 nodes for 15 minutes, then 1500 for 45 |

The server was restarted before each test. The test with 7 JRubies had a pause
of about 1.5 minutes after the first 30.

## Summary

The JVM splits most of the code cache into two halves, one of them for fully
optimized ("non-profiled") code:

| JRubies | Limit | Minutes | Peak use | Peak in the non-profiled half | Compiler switched off | puppetserver memory |
| --: | --: | --: | --: | --: | --: | --: |
| 4 | 240 MB | 90 | 157 MB | 97 of 117 MB | never | 3.7 GB |
| 4 | 512 MB | 90 | 216 MB | 101 of 253 MB | never | 3.9 GB |
| 7 | 240 MB | 60 | 187 MB | 117 of 117 MB | never | 5.8 GB |

- **4 JRubies:** twice the room changed the non-profiled half by 4 MB. The
  total was highest in the first 15 minutes and then fell, as the JVM discarded
  code it no longer needed.
- **7 JRubies:** the non-profiled half was within 1 MB of its limit after about
  49 minutes of load, and stayed there. The JVM didn't switch its compiler off.
  These tests don't show whether a full half slows the server down.
- **30 minutes is too short for a test like this.** With 7 JRubies, up to 9461
  methods were waiting for the optimizing compiler, and the half only filled
  once it had caught up.

With 4 JRubies, the tests on 8.19.0 ran on the same Mac with a similar load.
There, the non-profiled half filled up within 30 minutes at both limits.

## Failed runs in the 240 MB test

With 4 JRubies and 240 MB, 562 of 4232 agent runs failed or didn't finish. All
of them started between minutes 18 and 37. Up to 187 requests were waiting for a
JRuby, and the virtual machine's kernel logged an interrupt that took 42 ms. The
Mac was probably busy with something else, but nothing here proves that.

Every run after that succeeded, and so did every run in the other tests. The
code cache figures come from the end of the test, but **don't use its response
times**.

## Limits

- One test per configuration. In a 30-minute test with 4 JRubies and 512 MB, the
  non-profiled half reached 109 MB, so it varies by several MB.
- At 240 MB, it was still growing by about 2 MB every 30 minutes at the end. The
  tests don't cover days of uptime.
- The simulated codebase is small next to many real ones.
- These tests don't compare speed. The Mac was doing other things.

## Full results

The tables have a row for each step of the load, and leave out the first 4
minutes of each step. "Code cache, MB" is the highest sample.

### 4 JRubies, 240 MB

#### Agents

| Fleet | Runs/min | OK | Failed | Not started or finished | Catalog p50 | p95 | Max | Whole run p50 | Whole run p95 |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1000 | 33 | 367 | 0 | 0 | 2.04 s | 4.37 s | 7.53 s | 17 s | 21 s |
| 1500 | 48 | 134 | 395 | 0 | 52.14 s | 151.26 s | 184.16 s | 320 s | 774 s |
| 1500 | 53 | 555 | 4 | 19 | 8.91 s | 40.55 s | 82.21 s | 51 s | 244 s |
| 1500 | 50 | 551 | 0 | 0 | 3.30 s | 9.78 s | 15.55 s | 22 s | 37 s |
| 1500 | 51 | 560 | 0 | 0 | 5.66 s | 17.64 s | 28.26 s | 32 s | 73 s |
| 1500 | 50 | 554 | 0 | 0 | 5.57 s | 35.51 s | 46.19 s | 38 s | 150 s |

#### Server

| Fleet | CPU busy | Steal, max | JRubies in use | Waiting for one, max | Server RSS, MB | Old gen, min MB | Time in GC | Code cache, MB | OpenVoxDB queue, max |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1000 | 30 % | 0.0 % | 1.1 | 5 | 3465 | 1080 | 4.0 % | 157 | 1 |
| 1500 | 76 % | 0.0 % | 4.0 | 182 | 3542 | 1287 | 3.7 % | 152 | 2 |
| 1500 | 68 % | 0.0 % | 3.1 | 187 | 3617 | 1327 | 7.1 % | 153 | 1 |
| 1500 | 54 % | 0.0 % | 2.6 | 25 | 3659 | 1269 | 8.0 % | 151 | 1 |
| 1500 | 63 % | 0.0 % | 3.0 | 131 | 3692 | 1268 | 9.6 % | 152 | 1 |
| 1500 | 62 % | 0.0 % | 3.0 | 144 | 3693 | 1253 | 9.4 % | 154 | 1 |

### 4 JRubies, 512 MB

#### Agents

| Fleet | Runs/min | OK | Failed | Not started or finished | Catalog p50 | p95 | Max | Whole run p50 | Whole run p95 |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1000 | 33 | 367 | 0 | 0 | 3.39 s | 10.52 s | 17.55 s | 20 s | 37 s |
| 1500 | 48 | 529 | 0 | 0 | 14.15 s | 38.28 s | 51.17 s | 82 s | 129 s |
| 1500 | 53 | 578 | 0 | 0 | 3.82 s | 13.48 s | 20.72 s | 23 s | 47 s |
| 1500 | 50 | 551 | 0 | 0 | 2.51 s | 7.25 s | 13.71 s | 18 s | 34 s |
| 1500 | 51 | 560 | 0 | 0 | 3.72 s | 17.00 s | 27.72 s | 23 s | 73 s |
| 1500 | 50 | 554 | 0 | 0 | 3.70 s | 10.82 s | 18.79 s | 23 s | 42 s |

#### Server

| Fleet | CPU busy | Steal, max | JRubies in use | Waiting for one, max | Server RSS, MB | Old gen, min MB | Time in GC | Code cache, MB | OpenVoxDB queue, max |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1000 | 45 % | 0.0 % | 2.1 | 27 | 3598 | 1127 | 7.7 % | 216 | 1 |
| 1500 | 71 % | 0.0 % | 3.8 | 133 | 3736 | 1207 | 12 % | 189 | 1 |
| 1500 | 57 % | 0.0 % | 2.9 | 47 | 3793 | 1183 | 8.9 % | 180 | 1 |
| 1500 | 44 % | 0.0 % | 2.2 | 30 | 3840 | 1217 | 6.2 % | 176 | 1 |
| 1500 | 56 % | 0.0 % | 2.8 | 53 | 3873 | 1276 | 8.3 % | 171 | 2 |
| 1500 | 55 % | 0.0 % | 2.8 | 36 | 3875 | 1233 | 8.0 % | 173 | 1 |

### 7 JRubies, 240 MB, first 30 minutes

#### Agents

| Fleet | Runs/min | OK | Failed | Not started or finished | Catalog p50 | p95 | Max | Whole run p50 | Whole run p95 |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1000 | 33 | 367 | 0 | 0 | 2.08 s | 4.94 s | 7.54 s | 17 s | 20 s |
| 1500 | 48 | 529 | 0 | 0 | 2.75 s | 9.33 s | 18.71 s | 18 s | 37 s |

#### Server

| Fleet | CPU busy | Steal, max | JRubies in use | Waiting for one, max | Server RSS, MB | Old gen, min MB | Time in GC | Code cache, MB | OpenVoxDB queue, max |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1000 | 35 % | 0.0 % | 1.5 | 0 | 5343 | 1238 | 3.1 % | 175 | 1 |
| 1500 | 58 % | 0.0 % | 2.8 | 35 | 5417 | 1483 | 4.2 % | 178 | 1 |

### 7 JRubies, 240 MB, next 30 minutes

#### Agents

| Fleet | Runs/min | OK | Failed | Not started or finished | Catalog p50 | p95 | Max | Whole run p50 | Whole run p95 |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1500 | 50 | 1291 | 0 | 0 | 3.13 s | 10.92 s | 47.38 s | 19 s | 70 s |

#### Server

| Fleet | CPU busy | Steal, max | JRubies in use | Waiting for one, max | Server RSS, MB | Old gen, min MB | Time in GC | Code cache, MB | OpenVoxDB queue, max |
| :-- | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| 1500 | 60 % | 0.0 % | 3.3 | 36 | 5762 | 1648 | 6.3 % | 187 | 1 |
