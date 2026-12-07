module Amber
  module Pipe
    # The session handler provides a cookie based session.  The handler will
    # encode and decode the cookie and provide the hash in the context that can
    # be used to maintain data across requests.
    #
    # A request that sent no `Cookie` header and never asked for its session
    # has an empty, unchanged cookie session, so the pipe builds nothing for it.
    class Session < Base
      def call(context : HTTP::Server::Context)
        call_next(context)
        return if context.session_untouched_and_absent?

        session = context.session

        # Sliding expiration: reset the TTL on each request for adapter-based sessions
        if session.is_a?(Amber::Router::Session::AdapterSessionStore)
          session.touch
        end

        if session.changed?
          session.set_session
          context.cookies.write(context.response.headers)
        end
      end
    end
  end
end
