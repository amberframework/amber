require "colorize"
require "../validators/error"

module Amber
  module Exceptions
    class Base < Exception
      getter status_code : Int32 = 500

      # Writes this error to *response* as plain text. Outside development a
      # 5xx gets a fixed text and a request id, and the log gets this error
      # with the same id.
      def set_response(response)
        response.headers["Content-Type"] = "text/plain"
        response.print text_for_client
        response.status_code = status_code
      end

      private def text_for_client : String?
        return message if !Support::ServerFault.status?(status_code) || Support::ServerFault.shows_details?

        request_id = Support::ServerFault.new_request_id
        ::Log.for("error").error(exception: Support::LoggedException.for(self)) { "Error #{status_code} - Request ID: #{request_id}" }
        "#{Support::ServerFault::PUBLIC_MESSAGE}\nRequest ID: #{request_id}"
      end
    end

    # Raised by `Amber::Environment::Loader` when neither the plain nor the
    # encrypted environment file exists. *yml_path* and *enc_path* are the
    # absolute paths it looked for.
    class Environment < Exception
      getter yml_path : String
      getter enc_path : String

      # Builds the error for *environment* from the two paths looked for.
      def initialize(@yml_path : String, @enc_path : String, environment : String)
        super("Environment file not found for #{environment}: looked for #{@yml_path} and #{@enc_path}")
      end
    end

    # NOTE: Any exceptions which aren't part of and http request cycle shouldn't inherit from Base.
    class EncryptionKeyMissing < Exception
      # Builds the error naming the one key file *file_path* and the variable
      # *encrypt_env*.
      def initialize(file_path : String, encrypt_env : String)
        initialize([file_path], encrypt_env)
      end

      # Builds the error naming every key file in *list_of_file_paths*, in the
      # order they were tried, and the variable *encrypt_env*.
      def initialize(list_of_file_paths : Array(String), encrypt_env : String)
        list_of_sources = list_of_file_paths.map { |path| "'#{path}'" }
        super(%(Encryption key not found. Please set it via #{list_of_sources.join(" or ")} or 'ENV[#{encrypt_env}]'.\n\n))
      end
    end

    # Raised when the settings ask for TLS and the app does not
    # `require "amber/tls"`. TLS is opt-in: an app whose TLS ends at a proxy
    # links no OpenSSL; an app that serves HTTPS itself or sends mail over
    # STARTTLS adds that require to `config/application.cr`.
    class TLSNotCompiledIn < Exception
      def initialize(feature : String)
        super(%(#{feature} needs TLS, and this app does not require "amber/tls". Add `require "amber/tls"` to config/application.cr to use TLS.))
      end
    end

    # Raised when storing more than 4K of session data.
    class CookieOverflow < Base
    end

    class InvalidSignature < Base
    end

    class InvalidMessage < Base
    end

    class DuplicateRouteError < Base
      def initialize(route : Route)
        super("Route: #{route.verb} #{route.resource} is duplicated.")
      end
    end

    class RouteNotFound < Base
      def initialize(request)
        @status_code = 404
        super("The request was not found. #{RouteNotFound.method_shown_for(request)} - #{request.path}")
      end

      # The method the page names: GET for a request whose request line says
      # HEAD, which is answered as its GET without the body (RFC 9110 section
      # 9.3.2), so the page, and the Content-Length sent for it, are the same
      # as GET's (RFC 9110 section 8.6); the request's routed method otherwise,
      # HEAD included when a POST's override names it, since that page is sent.
      def self.method_shown_for(request : HTTP::Request) : String
        return "GET" if request.request_line_method == "HEAD"
        request.method
      end
    end

    # Raised when a request body or query cannot be parsed. Answered with
    # `400 Bad Request`.
    class BadRequest < Base
      def initialize(message : String)
        @status_code = 400
        super(message)
      end
    end

    # Raised when a request body declares a `charset` that is not a label of
    # the WHATWG Encoding Standard. Answered with `415 Unsupported Media
    # Type`. It is a `BadRequest` so that everything that handles a rejected
    # body handles this one.
    class UnsupportedCharset < BadRequest
      def initialize
        super("The request body's declared charset is not supported")
        @status_code = 415
      end
    end

    # Raised when request parameters exceed a bound in
    # `Amber::Configuration::ParamsConfig`. Answered with `400 Bad Request`.
    class ParameterLimitExceeded < BadRequest
      getter limit_name : String
      # The limit that was passed, as `Amber::Configuration::ParamsConfig` holds it.
      getter limit_value : UInt64

      def initialize(@limit_name : String, @limit_value : UInt64)
        super("Request parameters exceed the #{@limit_name} limit of #{@limit_value}.")
      end

      def initialize(message : String, @limit_name : String, @limit_value : UInt64)
        super(message)
      end
    end

    class Forbidden < Base
      def initialize(message : String?)
        @status_code = 403
        super(message || "Action is Forbidden.")
      end
    end

    module Controller
      # Raised when `redirect_to` or `redirect_back` refuses a location. The
      # location often comes from a request, so the message quotes at most
      # `QUOTED_LOCATION_SIZE` characters of it, with control characters
      # escaped.
      class Redirect < Base
        # The most characters of the location the message quotes.
        QUOTED_LOCATION_SIZE = 100_u8

        # Builds the message from the refused *location*. *advice* follows it
        # and states what the application can do about the refusal.
        def initialize(location : String, advice : String? = nil)
          super(String.build do |message|
            message << "Cannot redirect to this location: "
            quote(message, location)
            message << ". " << advice if advice
          end)
        end

        private def quote(message : String::Builder, location : String) : Nil
          location[0, QUOTED_LOCATION_SIZE].inspect_unquoted(message)
          message << "..." if location.size > QUOTED_LOCATION_SIZE
        end
      end

      # Raised when `redirect_back` has no page to use because the request's
      # `Referer` header holds what a client may not send: a value that is no
      # well-formed URL, or one with a fragment or user information. Answered
      # with `400 Bad Request` (RFC 9110 sections 10.1.3 and 15.5.1). It is a
      # `Redirect` so that everything that handles a refused redirect handles
      # this one.
      class MalformedReferer < Redirect
        # Builds the message for the client from the header's value. A value
        # with an `@` can hold a password, so it is never repeated.
        def initialize(referer : String)
          super(referer)
          @status_code = 400
          @message = if Amber::Controller::Helpers::RedirectReach.holds_user_information?(referer)
                       "The Referer header holds user information, which a client may not send"
                     elsif referer.includes?('@')
                       "The Referer header is not a well-formed URL"
                     else
                       String.build do |message|
                         message << "The Referer header is not a well-formed URL: "
                         quote(message, referer)
                       end
                     end
        end
      end
    end

    module Validator
      # Reports a failed parameter rule as a client error (RFC 9110 section
      # 15.5.1). The message includes field names and rule messages verbatim.
      # It omits the value field. Development pages can show request parameters
      # independently of the exception message.
      class ValidationFailed < BadRequest
        # Returns the original validation errors for application handlers.
        getter errors : Array(Amber::Validators::Error)

        # Builds the public message from the failed rules in declaration order.
        def initialize(@errors : Array(Amber::Validators::Error))
          if @errors.empty?
            super("Validation failed.")
          else
            details = @errors.join(", ") { |error| "#{error.param}: #{error.message}" }
            super("Validation failed. #{details}")
          end
        end
      end

      class InvalidParam < Base
        def initialize(param)
          super("The #{param} param was not found, make sure is typed correctly.")
        end
      end
    end
  end
end
