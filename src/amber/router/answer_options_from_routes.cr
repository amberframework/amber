module Amber::Router
  # Answers an `OPTIONS` request that reached the OPTIONS route a `get`,
  # `post`, `put`, `patch` or `delete` line draws beside its own route.
  # The answer comes from the route table alone: `204 No Content` with an
  # `Allow` header that lists every method drawn for the request's path
  # that the request could use (RFC 9110, section 9.3.7); a method whose
  # routes on the path all sit in a `constraint` block that rejects the
  # request is left out. No controller is built and no action or
  # filter runs, so an `OPTIONS` request never does the work of another
  # method. A CORS pipe in the pipeline adds its headers before this runs.
  #
  # A route drawn with `options` runs its own action instead.
  struct AnswerOptionsFromRoutes
    def initialize(@router : Router, @context : HTTP::Server::Context)
    end

    # Writes `204 No Content`, the `Allow` header and an empty body to the
    # context's response.
    def perform : Nil
      response = @context.response
      response.status_code = HTTP::Status::NO_CONTENT.code
      response.headers["Allow"] = @router.allowed_methods_at(@context.request.path, @context.request).join(", ")
      @context.content = ""
    end
  end
end
