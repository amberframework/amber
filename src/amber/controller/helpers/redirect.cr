module Amber::Controller::Helpers
  module Redirect
    def redirect_to(location : String, **args)
      Redirector.new(location, **args).redirect(self)
    end

    def redirect_to(action : Symbol, **args)
      Redirector.from_controller_action(
        controller_name_no_underscore, action, **args
      ).redirect(self)
    end

    def redirect_to(controller : Symbol | Class, action : Symbol, **args)
      Redirector.from_controller_action(controller, action, **args).redirect(self)
    end

    def redirect_back(**args)
      # Without a `Referer` header the location is empty, which the
      # redirector rejects with `Exceptions::Controller::Redirect`.
      Redirector.new(request.headers["Referer"]? || "", **args).redirect(self)
    end
  end

  private class Redirector
    DEFAULT_STATUS_CODE = 302
    LOCATION_HEADER     = "Location"

    getter location, status, params, flash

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
      new(location, status: status, params: params, flash: options[:flash]?)
    end

    def initialize(@location, @status = DEFAULT_STATUS_CODE, @params = nil, @flash = nil)
      raise_redirect_error(location) if location.empty?
      # The redirects Amber implements span RFC 9110 section 15.4.
      unless 300 <= @status <= 308
        raise ArgumentError.new("Redirect status must be in 300..308, got #{@status}")
      end
    end

    def redirect(controller)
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

    private def raise_redirect_error(location)
      if !location.url? || !location.chars.first == '/'
        raise Exceptions::Controller::Redirect.new(location)
      end
    end

    private def set_flash(controller)
      controller.flash.merge!(flash.not_nil!) unless flash.nil?
    end
  end
end
