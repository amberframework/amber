require "../constraint"

module Amber::Router::Constraints
  # Matches requests whose `Accept` header lists a given media type.
  #
  # With a version, it matches the versioned vendor media type that
  # `api_version "v1", strategy: :media_type` routes on: `Accept.new(
  # "application/vnd.myapp", "v1")` matches `application/vnd.myapp.v1` and
  # `application/vnd.myapp.v1+json`, and not `application/vnd.myapp.v10+json`.
  # Without one, it matches the media type itself: `Accept.new(
  # "application/json")` matches `application/json`.
  #
  # Each comma-separated entry of the header is compared without its
  # parameters (`;q=0.9`), ignoring case, as media types are compared.
  class Accept
    include Amber::Router::Constraint

    @expected_media_type : String
    @has_a_version : Bool

    def initialize(media_type : String, version : String? = nil)
      @has_a_version = !version.nil?
      expected = version ? "#{media_type}.#{version}" : media_type
      @expected_media_type = expected.downcase
    end

    def matches?(request : HTTP::Request) : Bool
      list_of_values = request.headers.get?("Accept")
      return false unless list_of_values

      list_of_values.any? do |value|
        value.split(',').any? { |entry| names_expected_media_type?(entry) }
      end
    end

    private def names_expected_media_type?(entry : String) : Bool
      media_type = entry.partition(';').first.strip.downcase
      return true if media_type == @expected_media_type
      # A versioned vendor type may carry a structured syntax suffix
      # (`+json`, `+xml`).
      return false unless @has_a_version

      media_type.starts_with?("#{@expected_media_type}+")
    end
  end
end
