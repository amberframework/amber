#!/bin/bash
# Allocation bisect on CBOR bytes per request: good at or below 11,000, bad above.
BIS=$CLAUDE_JOB_DIR/tmp/bisect
SHA=$(git rev-parse --short HEAD)
rm -rf $BIS/src && mkdir -p $BIS/src && git archive HEAD | tar -x -C $BIS/src
PB=$BIS/src/src/amber/router/parsers/param_budget.cr
[ -f $PB ] && /usr/bin/ruby -i -pe 'sub(/scratch = Bytes\.new\(SCRATCH_BYTES\)/, "buffer = uninitialized UInt8[8_192]; scratch = buffer.to_slice")' $PB
out=$(cd $BIS && cluster-pool dispatch --label "ac0 alloc bisect $SHA" --cores 2 --ram 3 --storage 2 --time 10m --wait 40m --on m4-mini-02 -- sh -c 'export PATH=/opt/homebrew/bin:/usr/local/bin:$PATH; /usr/bin/ruby alloc.rb' 2>&1)
line=$(echo "$out" | grep -E "^(ALLOC|BUILD_FAILED)")
echo "$SHA $line" >> $BIS/bisect-alloc.log
case "$line" in ALLOC*) ;; *) exit 125 ;; esac
cbor=$(echo "$line" | sed 's/.*cbor=//')
[ "$cbor" -le 11000 ]
