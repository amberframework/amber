require "json"
require "uuid"
require "../support/text_formats"

module Amber::Jobs
  # Wraps a job with metadata for queue management.
  #
  # A JobEnvelope carries all the information needed to track, schedule, retry,
  # and execute a job within the background processing system. It acts as the
  # transport container that moves through the queue adapter, worker, and scheduler.
  #
  # ## Fields
  #
  # - `id` - A unique UUID identifying this job instance
  # - `job_class` - The fully qualified Crystal class name for deserialization
  # - `payload` - JSON-serialized job data (constructor arguments)
  # - `queue` - The queue this job belongs to (e.g., "default", "critical")
  # - `attempts` - How many times this job has been attempted
  # - `max_retries` - Maximum number of retry attempts before the job is marked dead
  # - `scheduled_at` - When the job should be executed (supports delayed execution)
  # - `created_at` - When the job was originally enqueued
  # - `status` - Current lifecycle status of the job
  # - `last_error` - The error message from the most recent failed attempt, if any
  #
  # `JobEnvelope.from_json` reads each time as an RFC 3339 date-time such as
  # `2026-12-31T23:59:59Z`, and drops the fraction digits after the ninth. Any other
  # text raises `JSON::SerializableError`, which names the field. So do second 60 and
  # year 0000: RFC 3339 allows both, and `Time` cannot represent them.
  #
  # `#to_json` writes each time in its own zone, with whole seconds. RFC 3339 has no
  # offset with seconds and none of 24 hours or more, so a time with such an offset is
  # written in UTC, and raises `ArgumentError` when its UTC year is outside 0001 to 9999.
  struct JobEnvelope
    include JSON::Serializable

    enum Status
      Pending
      Running
      Completed
      Failed
      Dead
    end

    # :nodoc:
    #
    # Reads and writes a time as an RFC 3339 date-time (section 5.6). Public because
    # the code that `JSON::Serializable` generates refers to it by its full name.
    module DateTimeConverter
      # RFC 3339 sets no limit on fraction digits; `Time` holds nine.
      private DIGITS_AFTER_THE_NINTH = /(\.[0-9]{9})[0-9]+/

      def self.from_json(pull : JSON::PullParser) : Time
        line_number = pull.line_number
        column_number = pull.column_number
        text = pull.read_string
        time = parse?(text) if Support::TextFormats.iso8601_datetime?(text)

        time || raise JSON::ParseException.new("Expected an RFC 3339 date-time", line_number, column_number)
      end

      def self.to_json(value : Time, json : JSON::Builder) : Nil
        time = rfc3339_offset?(value.offset) ? value : value.to_utc
        time.to_json(json)
      end

      private def self.rfc3339_offset?(seconds : Int32) : Bool
        seconds.divisible_by?(60) && seconds.abs < 86_400
      end

      private def self.parse?(text : String) : Time?
        Time.parse_rfc3339(text.sub(DIGITS_AFTER_THE_NINTH, "\\1"))
      rescue Time::Format::Error | ArgumentError
        nil
      end
    end

    property id : String
    property job_class : String
    property payload : String
    property queue : String
    property attempts : Int32
    property max_retries : Int32

    @[JSON::Field(converter: Amber::Jobs::JobEnvelope::DateTimeConverter)]
    property scheduled_at : Time

    @[JSON::Field(converter: Amber::Jobs::JobEnvelope::DateTimeConverter)]
    property created_at : Time

    property status : Status
    property last_error : String?

    def initialize(
      @job_class : String,
      @payload : String,
      @queue : String = "default",
      @max_retries : Int32 = 3,
      @scheduled_at : Time = Time.utc,
      @status : Status = Status::Pending,
    )
      @id = UUID.random.to_s
      @attempts = 0
      @created_at = Time.utc
      @last_error = nil
    end

    # Returns true if the job is ready to be executed based on its scheduled time.
    def is_ready_to_run? : Bool
      @status == Status::Pending && Time.utc >= @scheduled_at
    end

    # Returns true if the job has exceeded its maximum retry attempts.
    def has_exceeded_max_retries? : Bool
      @attempts >= @max_retries
    end

    # Increments the attempt counter and sets the status to Running.
    def mark_as_running : Nil
      @attempts += 1
      @status = Status::Running
    end

    # Sets the status to Completed.
    def mark_as_completed : Nil
      @status = Status::Completed
    end

    # Sets the status to Failed with an error message.
    def mark_as_failed(error : String) : Nil
      @status = Status::Failed
      @last_error = error
    end

    # Sets the status to Dead (exceeded max retries, will not be retried).
    def mark_as_dead(error : String) : Nil
      @status = Status::Dead
      @last_error = error
    end

    # Resets the status to Pending for retry, updating the scheduled time
    # based on exponential backoff.
    def schedule_retry(backoff : Time::Span) : Nil
      @status = Status::Pending
      @scheduled_at = Time.utc + backoff
    end
  end
end
