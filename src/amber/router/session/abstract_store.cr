module Amber::Router::Session
  # All Session Stores should implement the following API
  abstract class AbstractStore
    abstract def id
    abstract def destroy
    abstract def update(hash : Hash(String | Symbol, String))
    abstract def set_session
    abstract def current_session

    # Gives the session a new id and keeps its data, and returns the new id.
    # `HTTP::Server::Context#regenerate_session!` calls it at sign-in. A
    # store that does not define it raises, so a sign-in never keeps its
    # old id unnoticed.
    def regenerate_id : String
      raise NotImplementedError.new("#{self.class}#regenerate_id, which regenerate_session! needs: give the session a new id, keep its data and return the new id")
    end

    # The session id this request's cookie carried when it arrived, or nil
    # when the request brought no session (or a session that has no id yet).
    # An id minted while the request is handled is not this: nothing has
    # given it to the visitor. `Amber::WebSockets::ClientSocket` binds
    # connection recovery to it. A store that does not override this names
    # no id, and recovery is then refused.
    def id_from_request : String?
      nil
    end
  end
end
