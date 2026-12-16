# 2026-12-15: Hetzner cpx62, code cache use with 4 to 30 JRubies

## Setup

- **Server:** Hetzner cpx62, 16 shared vCPUs, 31 GB memory, AlmaLinux 10.3,
  Java 21.0.13, OpenVox Server 8.19.0, agent 8.34.0. No OpenVoxDB.
- **Load generator:** Hetzner ccx23, 4 dedicated vCPUs, Ubuntu 24.04, agent
  8.34.0, on the same private network.
- **Workload:** [`site.pp`](../site.pp) with puppetlabs-apache 13.6.0,
  puppetlabs-mysql 18.0.0 and puppetlabs-firewall 8.6.0: a 1 MB catalog.
- **Procedure:** each configuration got 5 minutes of warm-up, at 16
  concurrent requests (32 for `thirty`), then 2 minutes at each level. The
  `-warm` runs repeat the levels straight after.
- **Configurations**, all with `environment_timeout = unlimited`:

| Label | JRubies | Heap | Code cache |
|---|---:|---:|---:|
| `default` | 4 | 2 GB | 240 MB, the JVM's default |
| `twelve` | 12 | 6656 MB | 1024 MB |
| `tuned`, the plan's recommendation | 15 | 8192 MB | 2048 MB |
| `thirty` | 30 | 15872 MB | 2048 MB |

`thirty` then ran at 32 concurrent requests for 30 minutes (`thirty-soak`)
and, after 5 idle minutes, for 3 hours (`thirty-soak2`), on the same JVM.

## Summary

At 32 concurrent requests, at the end of each configuration's run. The peak
is the highest since the JVM started, from `jcmd <PID> Compiler.codecache`:

| JRubies | Catalogs/min | p95 | puppetserver memory | Code cache in use | Per JRuby | Peak |
|---:|---:|---:|---:|---:|---:|---:|
| 4 | 95 | 21.2 s | 3.6 GB | 161 MB | 40 MB | 224 MB |
| 12 | 253 | 8.5 s | 9.3 GB | 498 MB | 41 MB | 561 MB |
| 15 | 276 | 8.0 s | 11.2 GB | 693 MB | 46 MB | 694 MB |
| 30 | 252 | 9.2 s | 21.5 GB | 1,251 MB | 42 MB | 1,272 MB |

- No configuration filled its code cache, and no request failed.
- With 30 JRubies, the code cache took about 90 minutes to level off in the
  long soak, then stayed between 1,230 and 1,254 MB.
- With 15 JRubies it was still growing when the run ended, so its figure is
  a minimum.
- The JVM's default of 240 MB was nearly full at its peak with 4 JRubies.
- 30 JRubies compiled 9% fewer catalogs than 15 and used almost twice the
  memory. With 16 vCPUs, the CPU was full either way.
- The JVM also frees code it no longer uses: the code cache fell by about
  160 MB in the first minute of the long soak, then grew again.
- In the larger pools, a few requests at the start of a level took 20 to 100
  seconds, most likely on JRubies that had served few requests until then.
  After the first minute of the long soak, none took more than 17 seconds.

## Limits

- **This doesn't show that 30 JRubies are safe with a 2048 MB code cache.** A
  user with that configuration reported it filling every two to three days
  ([#16](https://github.com/miharp/puppet-openvox_tune/issues/16)). This run
  was 3 hours long and did not reproduce that.
- One node's catalog from one environment, compiled over and over. Different
  catalogs, several environments and code deployments all load more code.
- Catalog compiles only: no fact uploads, reports or file serving.
- One run per configuration, on shared vCPUs. There was no CPU steal.

## Full results

### default

| Concurrent requests | Catalogs/min | p50 s | p95 s | Wait for a JRuby s | Compile s | Errors | CPU busy % | Steal % | RSS MB | Code cache MB |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 25.3 | 2.4 | 2.9 | 0.0 | 2.33 | 0 | 7 | 0 | 3431 | 143 |
| 4 | 91.5 | 2.6 | 3.1 | 0.0 | 2.57 | 0 | 30 | 0 | 3451 | 148 |
| 8 | 95.6 | 4.9 | 5.6 | 2.5 | 2.48 | 0 | 30 | 0 | 3463 | 148 |
| 16 | 95.6 | 9.9 | 10.7 | 7.4 | 2.50 | 0 | 30 | 0 | 3468 | 151 |
| 24 | 99.5 | 14.3 | 15.7 | 11.7 | 2.40 | 0 | 31 | 0 | 3518 | 154 |
| 32 | 100.1 | 18.7 | 20.5 | 15.9 | 2.38 | 0 | 31 | 0 | 3562 | 157 |

### default-warm

| Concurrent requests | Catalogs/min | p50 s | p95 s | Wait for a JRuby s | Compile s | Errors | CPU busy % | Steal % | RSS MB | Code cache MB |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 26.3 | 2.3 | 2.6 | 0.0 | 2.24 | 0 | 7 | 0 | 3563 | 156 |
| 4 | 96.7 | 2.5 | 2.9 | 0.0 | 2.43 | 0 | 30 | 0 | 3570 | 156 |
| 8 | 98.3 | 4.8 | 5.5 | 2.4 | 2.44 | 0 | 30 | 0 | 3577 | 157 |
| 16 | 95.6 | 9.9 | 11.0 | 7.4 | 2.51 | 0 | 31 | 0 | 3580 | 157 |
| 24 | 97.5 | 14.3 | 16.0 | 11.8 | 2.45 | 0 | 31 | 0 | 3587 | 159 |
| 32 | 94.6 | 20.1 | 21.2 | 16.7 | 2.52 | 0 | 30 | 0 | 3596 | 161 |

### tuned

| Concurrent requests | Catalogs/min | p50 s | p95 s | Wait for a JRuby s | Compile s | Errors | CPU busy % | Steal % | RSS MB | Code cache MB |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 21.7 | 2.6 | 4.1 | 0.0 | 2.74 | 0 | 10 | 0 | 10256 | 454 |
| 4 | 63.0 | 3.0 | 7.7 | 0.0 | 3.82 | 0 | 32 | 0 | 10525 | 506 |
| 8 | 107.7 | 3.3 | 10.0 | 0.0 | 4.50 | 0 | 53 | 0 | 10636 | 505 |
| 16 | 185.7 | 3.4 | 12.1 | 0.3 | 4.63 | 0 | 79 | 0 | 10812 | 543 |
| 24 | 197.6 | 6.2 | 11.7 | 2.6 | 4.45 | 0 | 82 | 0 | 10886 | 604 |
| 32 | 194.1 | 9.5 | 12.7 | 5.1 | 4.64 | 0 | 80 | 0 | 10953 | 615 |

### tuned-warm

| Concurrent requests | Catalogs/min | p50 s | p95 s | Wait for a JRuby s | Compile s | Errors | CPU busy % | Steal % | RSS MB | Code cache MB |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 25.8 | 2.3 | 2.8 | 0.0 | 2.29 | 0 | 9 | 0 | 10962 | 594 |
| 4 | 93.9 | 2.5 | 3.0 | 0.0 | 2.50 | 0 | 31 | 0 | 10973 | 587 |
| 8 | 180.2 | 2.6 | 3.1 | 0.0 | 2.61 | 0 | 59 | 0 | 10999 | 614 |
| 16 | 259.0 | 3.6 | 4.3 | 0.2 | 3.45 | 0 | 95 | 0 | 11049 | 652 |
| 24 | 270.6 | 5.3 | 6.2 | 2.0 | 3.30 | 0 | 96 | 0 | 11074 | 675 |
| 32 | 276.0 | 6.8 | 8.0 | 3.6 | 3.25 | 0 | 96 | 0 | 11155 | 693 |

### twelve

| Concurrent requests | Catalogs/min | p50 s | p95 s | Wait for a JRuby s | Compile s | Errors | CPU busy % | Steal % | RSS MB | Code cache MB |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 23.0 | 2.5 | 3.3 | 0.0 | 2.54 | 0 | 8 | 0 | 8759 | 395 |
| 4 | 84.1 | 2.7 | 3.6 | 0.0 | 2.78 | 0 | 32 | 0 | 8853 | 395 |
| 8 | 149.7 | 3.0 | 3.9 | 0.0 | 3.16 | 0 | 59 | 0 | 8938 | 426 |
| 16 | 164.3 | 4.3 | 5.6 | 1.4 | 4.25 | 0 | 73 | 0 | 9015 | 417 |
| 24 | 210.3 | 6.4 | 9.0 | 3.4 | 3.44 | 0 | 83 | 0 | 9132 | 483 |
| 32 | 229.6 | 8.3 | 9.1 | 5.1 | 3.10 | 0 | 84 | 0 | 9187 | 501 |

### twelve-warm

| Concurrent requests | Catalogs/min | p50 s | p95 s | Wait for a JRuby s | Compile s | Errors | CPU busy % | Steal % | RSS MB | Code cache MB |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 24.3 | 2.5 | 3.0 | 0.0 | 2.43 | 0 | 7 | 0 | 9205 | 503 |
| 4 | 94.7 | 2.5 | 2.9 | 0.0 | 2.48 | 0 | 29 | 0 | 9218 | 479 |
| 8 | 171.2 | 2.7 | 3.3 | 0.0 | 2.75 | 0 | 58 | 0 | 9236 | 486 |
| 16 | 245.4 | 3.8 | 4.8 | 0.9 | 2.92 | 0 | 83 | 0 | 9244 | 493 |
| 24 | 247.7 | 5.7 | 6.4 | 2.9 | 2.89 | 0 | 83 | 0 | 9253 | 492 |
| 32 | 252.7 | 7.5 | 8.5 | 4.7 | 2.82 | 0 | 82 | 0 | 9339 | 498 |

### thirty

| Concurrent requests | Catalogs/min | p50 s | p95 s | Wait for a JRuby s | Compile s | Errors | CPU busy % | Steal % | RSS MB | Code cache MB |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 17.7 | 2.7 | 4.7 | 0.0 | 3.37 | 0 | 10 | 0 | 18094 | 341 |
| 4 | 57.5 | 2.8 | 11.1 | 0.0 | 4.25 | 0 | 31 | 0 | 18247 | 411 |
| 8 | 94.9 | 3.0 | 13.5 | 0.0 | 4.98 | 0 | 48 | 0 | 18395 | 483 |
| 16 | 147.7 | 3.6 | 15.2 | 0.0 | 5.83 | 0 | 76 | 0 | 18518 | 525 |
| 24 | 184.8 | 4.7 | 19.0 | 0.0 | 7.19 | 0 | 92 | 0 | 18607 | 560 |
| 32 | 174.9 | 8.2 | 23.5 | 0.6 | 9.80 | 0 | 97 | 0 | 18685 | 584 |

### thirty-warm

| Concurrent requests | Catalogs/min | p50 s | p95 s | Wait for a JRuby s | Compile s | Errors | CPU busy % | Steal % | RSS MB | Code cache MB |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 9.4 | 3.1 | 54.3 | 0.0 | 6.69 | 0 | 11 | 0 | 18790 | 647 |
| 4 | 24.9 | 3.0 | 60.0 | 0.0 | 9.29 | 0 | 19 | 0 | 18901 | 729 |
| 8 | 77.5 | 3.7 | 14.8 | 0.0 | 5.78 | 0 | 39 | 0 | 19048 | 738 |
| 16 | 173.2 | 3.7 | 11.7 | 0.0 | 5.43 | 0 | 79 | 0 | 19085 | 693 |
| 24 | 204.1 | 5.2 | 13.8 | 0.0 | 6.69 | 0 | 97 | 0 | 19132 | 687 |
| 32 | 191.6 | 7.9 | 18.7 | 0.5 | 8.78 | 0 | 96 | 0 | 19201 | 708 |

### thirty-soak

| Concurrent requests | Catalogs/min | p50 s | p95 s | Wait for a JRuby s | Compile s | Errors | CPU busy % | Steal % | RSS MB | Code cache MB |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 32 | 233.6 | 7.6 | 13.2 | 0.5 | 7.70 | 0 | 97 | 0 | 20724 | 909 |

### thirty-soak2

| Concurrent requests | Catalogs/min | p50 s | p95 s | Wait for a JRuby s | Compile s | Errors | CPU busy % | Steal % | RSS MB | Code cache MB |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 32 | 252.1 | 7.6 | 9.2 | 0.4 | 7.14 | 0 | 98 | 0 | 21453 | 1254 |

### Compile time per minute (s)

- warmup-default: 0: 5.0, 1: 2.9, 2: 2.6, 3: 2.3, 4: 2.4, 5: 2.3
- default: 0: 2.4, 1: 2.3, 2: 2.5, 3: 2.6, 4: 2.4, 5: 2.6, 6: 2.5, 7: 2.5, 8: 2.4, 9: 2.4, 10: 2.4, 11: 2.4, 12: 2.4
- default-warm: 0: 2.3, 1: 2.2, 2: 2.4, 3: 2.4, 4: 2.5, 5: 2.4, 6: 2.6, 7: 2.5, 8: 2.5, 9: 2.3, 10: 2.5, 11: 2.5, 12: 2.6
- warmup-tuned: 0: 47.5, 1: 14.3, 2: 11.4, 3: 10.8, 4: 10.0, 5: 9.6
- tuned: 0: 3.3, 1: 2.3, 2: 5.2, 3: 2.9, 4: 4.8, 5: 4.1, 6: 4.7, 7: 4.5, 8: 4.3, 9: 4.5, 10: 4.9, 11: 4.6, 12: 4.1
- tuned-warm: 0: 2.3, 1: 2.3, 2: 2.5, 3: 2.5, 4: 2.6, 5: 2.6, 6: 3.5, 7: 3.4, 8: 3.2, 9: 3.4, 10: 3.2, 11: 3.2, 12: 3.2
- warmup-twelve: 0: 28.0, 1: 9.4, 2: 7.1, 3: 6.5, 4: 6.1, 5: 6.4
- twelve: 0: 2.6, 1: 2.5, 2: 2.9, 3: 2.7, 4: 3.4, 5: 3.0, 6: 2.9, 7: 5.4, 8: 4.0, 9: 3.2, 10: 3.1, 11: 3.0, 12: 3.3
- twelve-warm: 0: 2.5, 1: 2.4, 2: 2.5, 3: 2.5, 4: 2.7, 5: 2.8, 6: 2.9, 7: 2.9, 8: 2.8, 9: 2.9, 10: 2.8, 11: 2.8, 12: 2.8
- warmup-thirty: 1: 47.4, 2: 30.4, 3: 27.2, 4: 22.0, 5: 16.3
- thirty: 0: 4.9, 1: 2.5, 2: 6.9, 3: 3.0, 4: 4.9, 5: 4.9, 6: 6.0, 7: 5.4, 8: 5.8, 9: 7.9, 10: 7.5, 11: 9.9, 12: 10.2
- thirty-warm: 0: 54.0, 1: 3.7, 2: 3.0, 3: 12.5, 4: 5.6, 5: 6.2, 6: 6.5, 7: 5.2, 8: 5.4, 9: 7.1, 10: 7.5, 11: 8.6, 12: 9.1
- thirty-soak: 0: 9.1, 1: 8.3, 2: 8.3, 3: 8.0, 4: 8.1, 5: 8.1, 6: 8.3, 7: 8.1, 8: 7.9, 9: 7.9, 10: 8.0, 11: 8.3, 12: 7.6, 13: 7.6, 14: 7.7, 15: 7.6, 16: 7.3, 17: 7.5, 18: 7.4, 19: 7.2, 20: 7.3, 21: 7.3, 22: 7.4, 23: 7.1, 24: 7.5, 25: 7.3, 26: 7.2, 27: 7.6, 28: 7.4, 29: 7.4, 30: 5.5
- thirty-soak2: between 6.3 and 7.7 throughout

### Code cache in use per minute (MB)

- warmup-default, 240 MB reserved: 0: 160, 1: 151, 2: 147, 3: 150, 4: 146, 5: 142
- default, 240 MB reserved: 0: 143, 1: 143, 2: 144, 3: 148, 4: 148, 5: 147, 6: 149, 7: 151, 8: 152, 9: 153, 10: 155, 11: 156, 12: 157
- default-warm, 240 MB reserved: 0: 156, 1: 155, 2: 154, 3: 156, 4: 157, 5: 157, 6: 157, 7: 157, 8: 159, 9: 158, 10: 160, 11: 160, 12: 161
- warmup-tuned, 2048 MB reserved: 0: 298, 1: 306, 2: 340, 3: 374, 4: 407, 5: 417
- tuned, 2048 MB reserved: 0: 452, 1: 454, 2: 506, 3: 490, 4: 485, 5: 505, 6: 519, 7: 541, 8: 566, 9: 598, 10: 615, 11: 612, 12: 612
- tuned-warm, 2048 MB reserved: 0: 592, 1: 594, 2: 586, 3: 587, 4: 603, 5: 614, 6: 634, 7: 652, 8: 662, 9: 673, 10: 684, 11: 692, 12: 693
- warmup-twelve, 1024 MB reserved: 0: 309, 1: 304, 2: 279, 3: 325, 4: 377, 5: 380
- twelve, 1024 MB reserved: 0: 395, 1: 377, 2: 390, 3: 395, 4: 426, 5: 425, 6: 367, 7: 409, 8: 458, 9: 483, 10: 495, 11: 499, 12: 501
- twelve-warm, 1024 MB reserved: 0: 502, 1: 503, 2: 479, 3: 476, 4: 478, 5: 486, 6: 490, 7: 493, 8: 487, 9: 491, 10: 494, 11: 498, 12: 498
- warmup-thirty, 2048 MB reserved: 0: 266, 1: 296, 2: 292, 3: 301, 4: 286, 5: 273
- thirty, 2048 MB reserved: 0: 330, 1: 341, 2: 372, 3: 411, 4: 429, 5: 481, 6: 500, 7: 515, 8: 541, 9: 551, 10: 568, 11: 576, 12: 588
- thirty-warm, 2048 MB reserved: 0: 633, 1: 647, 2: 685, 3: 726, 4: 738, 5: 687, 6: 693, 7: 673, 8: 674, 9: 682, 10: 694, 11: 701, 12: 710
- thirty-soak, 2048 MB reserved: 0: 719, 1: 727, 2: 733, 3: 739, 4: 745, 5: 749, 6: 756, 7: 761, 8: 766, 9: 774, 10: 780, 11: 785, 12: 791, 13: 798, 14: 806, 15: 815, 16: 822, 17: 829, 18: 838, 19: 847, 20: 851, 21: 858, 22: 866, 23: 873, 24: 881, 25: 888, 26: 894, 27: 898, 28: 903, 29: 910, 30: 910
- thirty-soak2, 2048 MB reserved, every 10 minutes: 0: 919, 10: 820, 20: 906, 30: 1006, 40: 1120, 50: 1167, 60: 1197, 70: 1211, 80: 1227, 90: 1230, 100: 1235, 110: 1242, 120: 1244, 130: 1241, 140: 1243, 150: 1241, 160: 1247, 170: 1252, 180: 1251
