require "../../spec_helper"

describe Amber::Jobs::JobEnvelope do
  describe "#initialize" do
    it "creates an envelope with default values" do
      envelope = Amber::Jobs::JobEnvelope.new(
        job_class: "TestJob",
        payload: %({"name":"test"})
      )

      envelope.id.should_not be_empty
      envelope.job_class.should eq("TestJob")
      envelope.payload.should eq(%({"name":"test"}))
      envelope.queue.should eq("default")
      envelope.attempts.should eq(0)
      envelope.max_retries.should eq(3)
      envelope.status.should eq(Amber::Jobs::JobEnvelope::Status::Pending)
      envelope.last_error.should be_nil
      envelope.created_at.should be_close(Time.utc, 1.second)
      envelope.scheduled_at.should be_close(Time.utc, 1.second)
    end

    it "creates an envelope with custom values" do
      scheduled = Time.utc + 10.minutes

      envelope = Amber::Jobs::JobEnvelope.new(
        job_class: "CriticalJob",
        payload: "{}",
        queue: "critical",
        max_retries: 5,
        scheduled_at: scheduled
      )

      envelope.queue.should eq("critical")
      envelope.max_retries.should eq(5)
      envelope.scheduled_at.should eq(scheduled)
    end

    it "generates a unique UUID for each envelope" do
      envelope_a = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
      envelope_b = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")

      envelope_a.id.should_not eq(envelope_b.id)
    end
  end

  describe "#is_ready_to_run?" do
    it "returns true when status is pending and scheduled time has passed" do
      envelope = Amber::Jobs::JobEnvelope.new(
        job_class: "TestJob",
        payload: "{}",
        scheduled_at: Time.utc - 1.second
      )

      envelope.is_ready_to_run?.should be_true
    end

    it "returns false when scheduled time is in the future" do
      envelope = Amber::Jobs::JobEnvelope.new(
        job_class: "TestJob",
        payload: "{}",
        scheduled_at: Time.utc + 1.hour
      )

      envelope.is_ready_to_run?.should be_false
    end

    it "returns false when status is not pending" do
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
      envelope.mark_as_running

      envelope.is_ready_to_run?.should be_false
    end
  end

  describe "#has_exceeded_max_retries?" do
    it "returns false when attempts are below max retries" do
      envelope = Amber::Jobs::JobEnvelope.new(
        job_class: "TestJob",
        payload: "{}",
        max_retries: 3
      )

      envelope.has_exceeded_max_retries?.should be_false
    end

    it "returns true when attempts equal max retries" do
      envelope = Amber::Jobs::JobEnvelope.new(
        job_class: "TestJob",
        payload: "{}",
        max_retries: 3
      )

      3.times { envelope.mark_as_running }
      envelope.has_exceeded_max_retries?.should be_true
    end

    it "returns true when attempts exceed max retries" do
      envelope = Amber::Jobs::JobEnvelope.new(
        job_class: "TestJob",
        payload: "{}",
        max_retries: 2
      )

      3.times { envelope.mark_as_running }
      envelope.has_exceeded_max_retries?.should be_true
    end
  end

  describe "#mark_as_running" do
    it "increments attempts and sets status to Running" do
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")

      envelope.mark_as_running
      envelope.attempts.should eq(1)
      envelope.status.should eq(Amber::Jobs::JobEnvelope::Status::Running)

      # Calling again increments further
      envelope.status = Amber::Jobs::JobEnvelope::Status::Pending
      envelope.mark_as_running
      envelope.attempts.should eq(2)
    end
  end

  describe "#mark_as_completed" do
    it "sets status to Completed" do
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
      envelope.mark_as_running
      envelope.mark_as_completed

      envelope.status.should eq(Amber::Jobs::JobEnvelope::Status::Completed)
    end
  end

  describe "#mark_as_failed" do
    it "sets status to Failed and records the error" do
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
      envelope.mark_as_running
      envelope.mark_as_failed("Connection timeout")

      envelope.status.should eq(Amber::Jobs::JobEnvelope::Status::Failed)
      envelope.last_error.should eq("Connection timeout")
    end
  end

  describe "#mark_as_dead" do
    it "sets status to Dead and records the error" do
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
      envelope.mark_as_dead("Max retries exceeded")

      envelope.status.should eq(Amber::Jobs::JobEnvelope::Status::Dead)
      envelope.last_error.should eq("Max retries exceeded")
    end
  end

  describe "#schedule_retry" do
    it "sets status to Pending and updates scheduled_at with backoff" do
      envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
      envelope.mark_as_running
      envelope.mark_as_failed("Error")

      before_retry = Time.utc
      envelope.schedule_retry(30.seconds)

      envelope.status.should eq(Amber::Jobs::JobEnvelope::Status::Pending)
      envelope.scheduled_at.should be_close(before_retry + 30.seconds, 1.second)
    end
  end

  describe "JSON serialization" do
    it "serializes and deserializes an envelope" do
      original = Amber::Jobs::JobEnvelope.new(
        job_class: "TestJob",
        payload: %({"user_id":42}),
        queue: "critical",
        max_retries: 5
      )

      json = original.to_json
      restored = Amber::Jobs::JobEnvelope.from_json(json)

      restored.id.should eq(original.id)
      restored.job_class.should eq(original.job_class)
      restored.payload.should eq(original.payload)
      restored.queue.should eq(original.queue)
      restored.max_retries.should eq(original.max_retries)
      restored.status.should eq(original.status)
    end

    context "RFC 3339 section 5.6: the two times" do
      it "writes each as its own UTC date-time and restores both" do
        envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}", scheduled_at: Time.utc(2026, 12, 31, 23, 59, 59))
        envelope.created_at = Time.utc(2024, 2, 29, 12, 34, 56)

        written = Hash(String, String | Int32 | Nil).from_json(envelope.to_json)
        written["scheduled_at"].should eq "2026-12-31T23:59:59Z"
        written["created_at"].should eq "2024-02-29T12:34:56Z"

        restored = Amber::Jobs::JobEnvelope.from_json(envelope.to_json)
        restored.scheduled_at.should eq Time.utc(2026, 12, 31, 23, 59, 59)
        restored.created_at.should eq Time.utc(2024, 2, 29, 12, 34, 56)
      end

      it "rolls the second over into the next year" do
        envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}", scheduled_at: Time.utc(2026, 12, 31, 23, 59, 59) + 1.second)

        Hash(String, String | Int32 | Nil).from_json(envelope.to_json)["scheduled_at"].should eq "2027-01-01T00:00:00Z"
        Amber::Jobs::JobEnvelope.from_json(envelope.to_json).scheduled_at.should eq Time.utc(2027, 1, 1)
      end

      it "writes whole seconds, so a fraction is dropped" do
        envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}", scheduled_at: Time.utc(2026, 12, 31, 23, 59, 59, nanosecond: 999_999_999))

        Hash(String, String | Int32 | Nil).from_json(envelope.to_json)["scheduled_at"].should eq "2026-12-31T23:59:59Z"
        Amber::Jobs::JobEnvelope.from_json(envelope.to_json).scheduled_at.should eq Time.utc(2026, 12, 31, 23, 59, 59)
      end

      {
        "half an hour east"                          => {Time.local(2027, 1, 1, 5, 29, 59, location: Time::Location.fixed(19_800)), "2027-01-01T05:29:59+05:30"},
        "the last second of 9999, west of UTC"       => {Time.local(9999, 12, 31, 23, 59, 59, location: Time::Location.fixed(-3_600)), "9999-12-31T23:59:59-01:00"},
        "the first second of year 0001, east of UTC" => {Time.local(1, 1, 1, 0, 0, 0, location: Time::Location.fixed(3_600)), "0001-01-01T00:00:00+01:00"},
        "23:59 east"                                 => {Time.local(2027, 1, 1, 23, 58, 59, location: Time::Location.fixed(86_340)), "2027-01-01T23:58:59+23:59"},
        "23:59 west"                                 => {Time.local(2026, 12, 31, 0, 0, 59, location: Time::Location.fixed(-86_340)), "2026-12-31T00:00:59-23:59"},
      }.each do |description, (time, text)|
        it "writes a time in its own zone and reads it again: #{description}" do
          envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}", scheduled_at: time)
          envelope.created_at = time

          written = Hash(String, String | Int32 | Nil).from_json(envelope.to_json)
          written["scheduled_at"].should eq text
          written["created_at"].should eq text
          Amber::Jobs::JobEnvelope.from_json(envelope.to_json).scheduled_at.should eq time
        end
      end

      {
        "an ordinary time"             => {Time.local(2026, 12, 31, 20, 29, 44, location: Time::Location.fixed(-12_615)), "2026-12-31T23:59:59Z"},
        "the last second of 9999 UTC"  => {Time.local(9999, 12, 31, 20, 29, 44, location: Time::Location.fixed(-12_615)), "9999-12-31T23:59:59Z"},
        "the first second of 0001 UTC" => {Time.local(1, 1, 1, 3, 30, 15, location: Time::Location.fixed(12_615)), "0001-01-01T00:00:00Z"},
        "30 seconds"                   => {Time.local(2027, 1, 1, 0, 0, 29, location: Time::Location.fixed(30)), "2026-12-31T23:59:59Z"},
        "24 hours east"                => {Time.local(2027, 1, 1, 23, 59, 59, location: Time::Location.fixed(86_400)), "2026-12-31T23:59:59Z"},
        "24 hours west"                => {Time.local(2026, 12, 30, 23, 59, 59, location: Time::Location.fixed(-86_400)), "2026-12-31T23:59:59Z"},
        "24 hours and 1 minute east"   => {Time.local(2027, 1, 2, 0, 0, 59, location: Time::Location.fixed(86_460)), "2026-12-31T23:59:59Z"},
        "24 hours and 1 minute west"   => {Time.local(2026, 12, 30, 23, 58, 59, location: Time::Location.fixed(-86_460)), "2026-12-31T23:59:59Z"},
      }.each do |description, (time, text)|
        it "writes a time whose offset RFC 3339 does not have in UTC: #{description}" do
          envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}", scheduled_at: time)
          envelope.created_at = time

          written = Hash(String, String | Int32 | Nil).from_json(envelope.to_json)
          written["scheduled_at"].should eq text
          written["created_at"].should eq text
          Amber::Jobs::JobEnvelope.from_json(envelope.to_json).scheduled_at.should eq time
        end
      end

      {
        "one second after 9999 UTC"                 => Time.local(9999, 12, 31, 20, 29, 45, location: Time::Location.fixed(-12_615)),
        "one second before 0001 UTC"                => Time.local(1, 1, 1, 3, 30, 14, location: Time::Location.fixed(12_615)),
        "24 hours west, one second after 9999 UTC"  => Time.local(9999, 12, 31, 0, 0, 0, location: Time::Location.fixed(-86_400)),
        "24 hours east, one second before 0001 UTC" => Time.local(1, 1, 1, 23, 59, 59, location: Time::Location.fixed(86_400)),
      }.each do |description, time|
        it "raises for a time whose offset RFC 3339 does not have and whose UTC year has no four digits: #{description}" do
          envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}", scheduled_at: time)

          expect_raises(ArgumentError, "Invalid time: seconds out of range") { envelope.to_json }
        end
      end

      it "schedules an envelope for its creation when no time is given" do
        before = Time.utc
        envelope = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}")
        after = Time.utc

        (before <= envelope.scheduled_at <= envelope.created_at <= after).should be_true
      end

      {"scheduled_at", "created_at"}.each do |field|
        {
          "words"                       => "nope",
          "a date with a word"          => "2026-12-31 at noon",
          "text after the zone"         => "2026-12-31T23:59:59Zjunk",
          "no T"                        => "2026-12-3123:59:59Z",
          "no zone"                     => "2026-12-31T23:59:59",
          "an offset without its colon" => "2026-12-31T23:59:59+0530",
          "second 60"                   => "2026-12-31T23:59:60Z",
          "year 0000"                   => "0000-12-31T23:59:59Z",
          "hour 24"                     => "2026-12-31T24:00:00Z",
          "February 29 of a short year" => "2026-02-29T12:00:00Z",
          "an empty text"               => "",
        }.each do |description, text|
          it "refuses #{description} as #{field} with a JSON error that names the field, and reads the next envelope" do
            json = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}", scheduled_at: Time.utc(2026, 12, 31, 23, 59, 59)).to_json
            malformed = json.sub(/"#{field}":"[^"]+"/, %("#{field}":"#{text}"))
            malformed.should_not eq json

            error = expect_raises(JSON::SerializableError, "Expected an RFC 3339 date-time") { Amber::Jobs::JobEnvelope.from_json(malformed) }
            error.klass.should eq "Amber::Jobs::JobEnvelope"
            error.attribute.should eq field
            Amber::Jobs::JobEnvelope.from_json(json).scheduled_at.should eq Time.utc(2026, 12, 31, 23, 59, 59)
          end
        end

        {
          "the last second of a day" => {"2026-12-31T23:59:59Z", Time.utc(2026, 12, 31, 23, 59, 59)},
          "a leap day"               => {"2024-02-29T00:00:00Z", Time.utc(2024, 2, 29)},
          "an offset"                => {"2027-01-01T05:29:59+05:30", Time.utc(2026, 12, 31, 23, 59, 59)},
          "a fraction"               => {"2026-12-31T23:59:59.123456789Z", Time.utc(2026, 12, 31, 23, 59, 59, nanosecond: 123_456_789)},
          "twelve fraction digits"   => {"2026-12-31T23:59:59.999999999999Z", Time.utc(2026, 12, 31, 23, 59, 59, nanosecond: 999_999_999)},
          "ten digits and an offset" => {"2027-01-01T05:29:59.1234567891+05:30", Time.utc(2026, 12, 31, 23, 59, 59, nanosecond: 123_456_789)},
          "the first year"           => {"0001-01-01T00:00:00Z", Time.utc(1, 1, 1)},
          "lowercase t and z"        => {"2026-12-31t23:59:59z", Time.utc(2026, 12, 31, 23, 59, 59)},
        }.each do |description, (text, instant)|
          it "reads #{description} as #{field}" do
            json = Amber::Jobs::JobEnvelope.new(job_class: "TestJob", payload: "{}").to_json
            restored = Amber::Jobs::JobEnvelope.from_json(json.sub(/"#{field}":"[^"]+"/, %("#{field}":"#{text}")))

            {"scheduled_at" => restored.scheduled_at, "created_at" => restored.created_at}[field].should eq instant
          end
        end
      end
    end
  end
end
