require "http/server/handler"
require "./chunked_content_keeps_read_failure"
{% unless flag?(:without_zlib) %}
  require "compress/deflate"
  require "compress/gzip"
  require "compress/zlib"
{% end %}

{% if compare_versions(Crystal::VERSION, "1.22.0") < 0 %}
  module Amber
    class Server
      # :nodoc:
      # The handler `Amber::HTTP2::DualProtocolServer` puts around the app on
      # Crystal before 1.22 with connection deadlines off, where stdlib's own
      # processor serves HTTP/1.1. That processor runs an upgrade handler
      # without checking the request body (Crystal 1.20). When the chunked
      # body the server built for the request failed to read, the connection
      # is closed instead of handed to the app's upgrade handler, because the
      # failed read may have stopped anywhere in the body's framing. With
      # deadlines on, `RequestProcessorWithDeadlines` does the same, and on
      # Crystal 1.22 and later `RequestLoop` stops before the upgrade.
      #
      # Crystal before 1.21.1 hands the app a decompressing reader for a
      # `gzip` or `deflate` body, which hides whether the body under it
      # failed, so an upgrade after such a body closes the connection too.
      class CloseUpgradeAfterFailedBody
        include HTTP::Handler

        # The upgrade handler that runs instead of the app's: it closes the
        # connection.
        private CLOSE_INSTEAD_OF_UPGRADE = ->(io : IO) : Nil { io.close }

        def initialize(@app_handler : HTTP::Handler)
        end

        def call(context : HTTP::Server::Context) : Nil
          server_body = context.request.body
          begin
            @app_handler.call(context)
          ensure
            response = context.response
            if response.upgrade_handler && body_may_have_failed?(server_body)
              response.upgrade_handler = CLOSE_INSTEAD_OF_UPGRADE
            end
          end
        end

        # Whether *server_body*, the body the server built, failed to read,
        # or is a decompressing reader whose body under it cannot be checked.
        private def body_may_have_failed?(server_body : IO?) : Bool
          return server_body.read_failed? if server_body.is_a?(HTTP::ChunkedContent)

          {% if flag?(:without_zlib) %}
            false
          {% else %}
            server_body.is_a?(Compress::Gzip::Reader) ||
              server_body.is_a?(Compress::Deflate::Reader) ||
              server_body.is_a?(Compress::Zlib::Reader)
          {% end %}
        end
      end
    end
  end
{% end %}
