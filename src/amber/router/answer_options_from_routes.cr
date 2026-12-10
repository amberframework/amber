module Amber::Router
  # Answers an `OPTIONS` request that reached the OPTIONS route a `get`,
  # `post`, `put`, `patch` or `delete` line draws beside its own route.
  # The answer comes from the route table alone: `204 No Content` with an
  # `Allow` header that lists every method drawn for the request's path
  # (RFC 9110, section 9.3.7). No controller is built and no action or
  # filter runs, so an `OPTIONS` request never does the work of another
  # method. A CORS pipe in the pipeline adds its headers before this runs.
  #
  # A route drawn with `options` runs its own action instead.
  struct AnswerOptionsFromRoutes
    def initialize(@router : Router, @context : HTTP::Server::Context)
    end

    def perform : Nil
      response = @context.response
      response.status_code = HTTP::Status::NO_CONTENT.code
      response.headers["Allow"] = @router.allowed_methods_at(@context.request.path).join(", ")
      @context.content = ""
    end
  end
end
