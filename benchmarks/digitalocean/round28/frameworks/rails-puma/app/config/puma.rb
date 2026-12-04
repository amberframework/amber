# Puma for the 1-vCPU, 512 MB target, from Rails' generated config/puma.rb and Puma's deployment
# guide (docs/deployment/README.md); the reasons are in ../README.md.
#
# Single mode (no `workers`): Puma's guide says to use single mode with MRI where only 1 CPU core
# is available; cluster mode needs at least 2 cores, so `preload_app!` (a cluster-mode setting)
# does not apply. Threads: Rails' generated default of 3 (RAILS_MAX_THREADS).
threads_count = ENV.fetch("RAILS_MAX_THREADS", 3)
threads threads_count, threads_count

port_number = Integer(ENV.fetch("PORT"))
bind_address = ENV.fetch("BIND")

case ENV.fetch("R28_MODE")
when "tls"
  # Puma's own TLS listener (MiniSSL over the system OpenSSL 3). TLS 1.3 only: Puma has no option
  # above `no_tlsv1_1`, so run.sh points OPENSSL_CONF at ../tls/openssl.cnf, which turns
  # TLS 1.2 off and puts X25519 first; Puma itself prefers the server's cipher order, and
  # `ssl_ciphersuites` puts TLS_AES_128_GCM_SHA256 first. low_latency (TCP_NODELAY) is Puma's
  # default and is stated here so the setting is on record.
  ssl_bind bind_address, port_number,
    cert: ENV.fetch("TLS_CERT"),
    key: ENV.fetch("TLS_KEY"),
    verify_mode: "none",
    no_tlsv1_1: true,
    ssl_ciphersuites: "TLS_AES_128_GCM_SHA256:TLS_CHACHA20_POLY1305_SHA256:TLS_AES_256_GCM_SHA384",
    low_latency: true
when "plain"
  bind "tcp://#{bind_address}:#{port_number}"
else
  raise "R28_MODE must be tls or plain"
end

# Request logging off: Puma logs no requests unless `log_requests` is on (its default is off).
log_requests false
quiet

pidfile ENV["PIDFILE"] if ENV["PIDFILE"]
