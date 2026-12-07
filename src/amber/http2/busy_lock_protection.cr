module Amber::HTTP2
  # :nodoc:
  #
  # How the two locks taken for every message and request protect
  # themselves: a connection's (`ServeConnection`) and the inline tunnel
  # sweep's (`InlineTunnelSweep`).
  #
  # - A `--release` build: `Unchecked`. The lock does not record which
  #   fiber holds it. That record costs two `Fiber.current` lookups per take,
  #   over half of what the lock costs a relayed WebSocket message.
  # - Every other build, so every spec run and development server:
  #   `Checked`. A fiber that takes a lock it already holds raises
  #   `Sync::Error::Deadlock`, where an unchecked lock would wait forever.
  #
  # `-Damber_checked_locks` keeps the checks in a `--release` build, to
  # drive a server at full speed and prove no take is recursive.
  BUSY_LOCK_PROTECTION = {% if flag?(:release) && !flag?(:amber_checked_locks) %}
                           Mutex::Protection::Unchecked
                         {% else %}
                           Mutex::Protection::Checked
                         {% end %}
end
