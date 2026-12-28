#!/usr/bin/env bash
# Prints the peak memory and the CPU time of the container it runs in, as counted by the kernel.
# Prometheus reads values every 10 s, so it misses short peaks.
set -euo pipefail

peak=$(</sys/fs/cgroup/memory.peak)
read -r _ usec </sys/fs/cgroup/cpu.stat
printf 'job_memory %d MiB\n' $((peak / 1048576))
printf 'job_cpu %d.%02d s\n' $((usec / 1000000)) $((usec % 1000000 / 10000))
