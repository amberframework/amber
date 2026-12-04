#!/bin/bash
# usage: build_probe.sh <src-tree-dir> <label>  (runs inside a cluster-pool job folder)
set -e
export PATH=/opt/homebrew/bin:/usr/local/bin:$PATH
tree=$1; label=$2
/usr/bin/ruby -e 'src = File.read(ARGV[0]); cut = src.index("\nhost = \"127.0.0.1\""); File.write(ARGV[1], src[0...cut] + File.read(ARGV[2]))' server.cr $tree/benchmarks/alloc_trace.cr alloc_trace_tail.cr
cd $tree && crystal build benchmarks/alloc_trace.cr --debug -o ../probe-$label 2>&1 | tail -20
cd .. && ./probe-$label trace > trace-$label.txt 2>&1; tail -3 trace-$label.txt; grep -E "^(TOTAL|TRACE)" trace-$label.txt
