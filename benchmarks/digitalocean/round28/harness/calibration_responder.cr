# Calibration responder for the Round 28 harness (PLAN section 11a.3c): a minimal HTTP
# server the load generator drives on a temporary 4-vCPU droplet, to prove the generator can
# push at least three times what the $4 target reaches. Start one process per vCPU; they
# share the port through SO_REUSEPORT.
require "http/server"

host = ARGV[0]? || "0.0.0.0"
port = (ARGV[1]? || "41019").to_i

server = HTTP::Server.new do |context|
  context.request.body.try &.skip_to_end
  context.response.content_type = "application/json"
  context.response.print %({"ok":true})
end
server.bind_tcp(host, port, reuse_port: true)
server.listen
