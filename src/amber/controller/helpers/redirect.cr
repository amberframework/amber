module Amber::Controller::Helpers
  module Redirect
    # Sends the browser to *location*: a path (`"/pets"`), a reference relative
    # to the request (`"?page=2"`, `"#top"`, `"edit"`), or an `http` or `https`
    # URL with the request's own host and port.
    #
    # Any other host needs `allow_other_host: true`, for example a login
    # provider. The option belongs in calls whose location the application
    # chose; a location taken from a request goes without it.
    #
    # ```
    # redirect_to "/pets", status: 303, flash: {"success" => "Pet saved"}
    # redirect_to params["next"]? || "/"
    # redirect_to "https://login.example/authorize", allow_other_host: true
    # ```
    #
    # An absolute URL counts as this host when its host and port match the
    # `Host` header, compared as the CSRF pipe compares origins. A step up from
    # `http` to `https` is accepted. A step down from `https` to `http` needs
    # the option, because it takes the visitor off an encrypted connection.
    # Behind a proxy, `HTTP::Request#scheme` decides which one the visitor
    # used, and the proxy must pass the public `Host` on.
    #
    # Raises `Exceptions::Controller::Redirect` for a refused location. An
    # empty location, another scheme such as `javascript:`, a control character
    # and a malformed URL are refused with the option too.
    #
    # Also takes `status:` (300 to 308, 302 by default), `params:` (added to
    # the query) and `flash:`.
    def redirect_to(location : String, **args)
      Redirector.new(location, **args).redirect(self)
    end

    # Sends the browser to the route of *action* in this controller, and takes
    # the same options. *params* fill the route's placeholders first; the rest
    # go to the query.
    def redirect_to(action : Symbol, **args)
      Redirector.from_controller_action(
        controller_name_no_underscore, action, **args
      ).redirect(self)
    end

    # Sends the browser to the route of *action* in *controller*, and takes the
    # same options.
    def redirect_to(controller : Symbol | Class, action : Symbol, **args)
      Redirector.from_controller_action(controller, action, **args).redirect(self)
    end

    # Sends the browser back to the page in the `Referer` header, or to
    # *fallback_location* when `#redirect_to` would refuse that page or the
    # header is empty or missing.
    #
    # ```
    # redirect_back(fallback_location: "/pets")
    # redirect_back(fallback_location: "/pets", status: 303, flash: {"success" => "Pet saved"})
    # ```
    #
    # Takes the same options as `#redirect_to`, for whichever page it uses. A
    # `Referer` on another host needs `allow_other_host: true`.
    #
    # The fallback goes through the same check: a refused one raises
    # `Exceptions::Controller::Redirect`. Without a fallback, a refused, empty
    # or missing `Referer` raises it, and the visitor gets a 500: the request
    # was in order and the action had no page for it. A refused `Referer` that
    # a client may not send (no well-formed URL, or one with a fragment or user
    # information) raises `Exceptions::Controller::MalformedReferer`, a
    # `Redirect` that answers 400.
    def redirect_back(*, fallback_location : String? = nil, allow_other_host : Bool = false, **args) : Int32
      location = request.headers["Referer"]? || ""
      unless RedirectReach.of(location, request).accepted?(allow_other_host)
        if fallback_location
          location = fallback_location
        elsif RedirectReach.malformed_referer?(location)
          raise Exceptions::Controller::MalformedReferer.new(location)
        end
      end
      Redirector.new(location, **args, allow_other_host: allow_other_host).redirect(self)
    end
  end

  private class Redirector
    DEFAULT_STATUS_CODE = 302
    LOCATION_HEADER     = "Location"

    getter location, status, params, flash
    getter? allow_other_host : Bool

    @location : String
    @status : Int32 = DEFAULT_STATUS_CODE
    @params : Hash(String, String)? = nil
    @flash : Hash(String, String)? = nil

    def self.from_controller_action(controller : Class, action : Symbol, **options)
      route = Amber::Server.router.match_by_controller_action(controller.to_s.downcase, action)
      redirect(route, **options)
    end

    def self.from_controller_action(controller : Symbol | String, action : Symbol, **options)
      route = Amber::Server.router.match_by_controller_action("#{controller}controller", action)
      redirect(route, **options)
    end

    def self.redirect(route, **options)
      params = options[:params]?
      location, params = route.not_nil!.substitute_keys_in_path(params)
      status = options[:status]? || DEFAULT_STATUS_CODE
      new(location, status: status, params: params, flash: options[:flash]?, allow_other_host: options[:allow_other_host]? || false)
    end

    def initialize(@location, @status = DEFAULT_STATUS_CODE, @params = nil, @flash = nil, @allow_other_host = false)
      raise Exceptions::Controller::Redirect.new(location) if location.empty?
      # The redirects Amber implements span RFC 9110 section 15.4.
      unless 300 <= @status <= 308
        raise ArgumentError.new("Redirect status must be in 300..308, got #{@status}")
      end
    end

    def redirect(controller)
      check_location(controller.request)
      set_flash(controller)
      url_path = encode_query_string(location, params)
      controller.response.headers[LOCATION_HEADER] = url_path
      controller.halt!(status, "Redirecting to #{url_path}")
    end

    # Adds `params` to the query of `location`: after `?` when the location
    # has no query, after `&` when it has one, and before any `#fragment`.
    private def encode_query_string(location, params)
      return location if params.nil? || params.empty?

      fragment_index = location.index('#') || location.size
      path_and_query = location[0, fragment_index]
      String.build do |url|
        url << path_and_query
        if !path_and_query.includes?('?')
          url << '?'
        elsif !path_and_query.ends_with?('?') && !path_and_query.ends_with?('&')
          url << '&'
        end
        HTTP::Params.encode(url, params)
        url << location[fragment_index..]
      end
    end

    # Raises unless a browser that sent *request* may be sent to `location`.
    # `params` need no check of their own: they are percent-encoded into the
    # query, after the part of the location that names a host.
    private def check_location(request : HTTP::Request) : Nil
      reach = RedirectReach.of(location, request)
      return if reach.accepted?(allow_other_host?)

      raise Exceptions::Controller::Redirect.new(location, reach.advice)
    end

    private def set_flash(controller)
      controller.flash.merge!(flash.not_nil!) unless flash.nil?
    end
  end
end
