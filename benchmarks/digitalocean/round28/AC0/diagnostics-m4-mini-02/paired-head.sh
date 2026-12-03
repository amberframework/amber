export PATH=/opt/homebrew/bin:/usr/local/bin:$PATH
for round in 1 2; do
  BODY=request.json TYPE=application/json /usr/bin/ruby pair.rb | sed "s/^/json round$round /"
  BODY=request.cbor TYPE=application/cbor /usr/bin/ruby pair.rb | sed "s/^/cbor round$round /"
done
