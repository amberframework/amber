#!/bin/bash
# usage: run_cpu.sh LABEL... ; builds each tree (dir named LABEL) in release with cpu_tail.cr, then alternates runs
set -e
export PATH=/opt/homebrew/bin:/usr/local/bin:$PATH
for l in "$@"; do
  /usr/bin/ruby -e 'src = File.read(ARGV[0]); cut = src.index("\nhost = \"127.0.0.1\""); File.write(ARGV[1], src[0...cut] + File.read(ARGV[2]))' server.cr $l/benchmarks/cpu_bench.cr cpu_tail.cr
  (cd $l && crystal build benchmarks/cpu_bench.cr --release -o ../bench-$l) &
done
wait
for round in 1 2 3 4 5 6 7 8 9; do
  for l in "$@"; do echo "round $round $l $(GC_MARKERS=1 ./bench-$l ${ROUNDS:-10} "${PAYLOADS:-P0 P1 P2}" | tr '\n' ' ')"; done
done
