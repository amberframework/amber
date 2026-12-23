# CI builds this entry point separately so these overrides only run in
# the orphaned-read controls. Each variant starts in a fresh process.
require "../../amber/http2/reading_beside_inline_tunnel_spec"

class Amber::HTTP2::ServeConnection
  private def end_inline_tunnel_socket_read : Nil
    if ENV["ORPHAN_VARIANT"]? == "resume-after-eof"
      @lock.synchronize do
        @is_tunnel_reading_socket = false
        @has_read_to_end = true
        resume_reading_after_tunnel_serve_ended
        start_inline_tunnel_clock(Time.instant)
        abort_streams
        begin_closing("reading ended")
      end
      wake_writer
    else
      previous_def
    end
  end

  private def resume_reading_after_tunnel_serve_ended : Nil
    previous_def unless ENV["ORPHAN_VARIANT"]? == "no-resume"
  end
end
