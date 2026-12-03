#!/bin/bash
# git bisect run helper: archive this commit, measure it on m4-mini-02, decide good/bad/skip.
BIS=$CLAUDE_JOB_DIR/tmp/bisect
rm -rf $BIS/src && mkdir -p $BIS/src && git archive HEAD | tar -x -C $BIS/src
[ -f $BIS/src/benchmarks/schema_contract_http_server.cr ] || exit 125
out=$(cd $BIS && cluster-pool dispatch --label "ac0 bisect $(git rev-parse --short HEAD)" --cores 4 --ram 4 --storage 2 --time 10m --on m4-mini-02 -- sh -c 'export PATH=/opt/homebrew/bin:/usr/local/bin:$PATH; /usr/bin/ruby one.rb' 2>&1)
line=$(echo "$out" | grep -E "^(CPU_US|BUILD_FAILED)")
echo "$(git rev-parse --short HEAD) $line" >> $BIS/bisect.log
case "$line" in
  BUILD_FAILED*|"") exit 125 ;;
esac
worst=$(echo "$line" | awk '{m=$2; for(i=3;i<=NF;i++) if($i>m) m=$i; print m}')
awk -v w="$worst" 'BEGIN { exit (w > 22) ? 1 : 0 }'
