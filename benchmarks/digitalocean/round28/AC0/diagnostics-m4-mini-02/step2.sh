#!/bin/bash
BIS=$CLAUDE_JOB_DIR/tmp/bisect
SHA=$(git rev-parse --short HEAD)
rm -rf $BIS/src && mkdir -p $BIS/src && git archive HEAD | tar -x -C $BIS/src
[ -f $BIS/src/benchmarks/schema_contract_http_server.cr ] || exit 125
out=$(cd $BIS && cluster-pool dispatch --label "ac0 cbor bisect $SHA" --cores 4 --ram 4 --storage 2 --time 10m --wait 40m --on m4-mini-02 -- sh -c 'export PATH=/opt/homebrew/bin:/usr/local/bin:$PATH; /usr/bin/ruby pair.rb' 2>&1)
line=$(echo "$out" | grep -E "^(PAIR|BUILD_FAILED)")
echo "$SHA $line" >> $BIS/bisect-cbor.log
case "$line" in PAIR*) ;; *) exit 125 ;; esac
ratio=$(echo "$line" | sed 's/.*ratio=//')
awk -v r="$ratio" 'BEGIN { exit (r > 1.10) ? 1 : 0 }'
