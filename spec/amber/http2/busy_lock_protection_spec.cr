require "../../spec_helper"
require "../../support/fixture_compiler"

ExampleDeadline.cover_this_file

private class BusyLockSpecHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
  end
end

# A backend that writes as it is called and, as one that sends its entries
# over a WebSocket of the connection does, takes the connection's lock.
private class LogBackendThatTakesTheConnectionLock < Log::Backend
  getter entry_message = Channel(String).new(8)

  def initialize(@connection : Amber::HTTP2::ServeConnection)
    super(:direct)
  end

  def write(entry : Log::Entry) : Nil
    @connection.over?
    @entry_message.send(entry.message)
  end
end

private def busy_lock_spec_connection : Amber::HTTP2::ServeConnection
  policy = Amber::HTTP2::ConnectionPolicy.new(Amber::Configuration::HTTP2Config.new)
  Amber::HTTP2::ServeConnection.new(IO::Memory.new, BusyLockSpecHandler.new, policy)
end

private def logging_http2_to(backend : Log::Backend, &) : Nil
  log = Amber::HTTP2::Log
  previous_backend = log.backend
  previous_level = log.level
  log.backend = backend
  log.level = :debug
  begin
    yield
  ensure
    log.backend = previous_backend
    log.level = previous_level
  end
end

# Builds the fixture with *list_of_flags* and returns what it printed.
private def lock_protection_in_build_with(list_of_flags : Array(String)) : String
  source = File.join(__DIR__, "../../fixtures/http2/busy_lock_protection.cr")
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run(FixtureCompiler.executable, ["run", "--no-debug"] + list_of_flags + [source], output: output, error: error)
  fail "the fixture did not run: #{error}" unless status.success?
  output.to_s
end

module Amber::HTTP2
  describe "BUSY_LOCK_PROTECTION" do
    # `-Drelease` sets the flag `--release` sets, without its optimizations.
    it "leaves the connection's and the sweep's locks unchecked in a release build" do
      lock_protection_in_build_with(["-Drelease"]).should eq "connection unchecked\nsweep unchecked\n"
    end

    it "keeps them checked in a release build with -Damber_checked_locks" do
      lock_protection_in_build_with(["-Drelease", "-Damber_checked_locks"]).should eq "connection checked\nsweep checked\n"
    end

    {% unless flag?(:release) && !flag?(:amber_checked_locks) %}
      it "raises in a spec build when a fiber takes the connection's lock it holds" do
        connection = busy_lock_spec_connection
        expect_raises(Exception, /recursively/) do
          connection.@lock.synchronize { connection.over? }
        end
      end

      it "raises in a spec build when a fiber takes the sweep's lock it holds" do
        sweep = InlineTunnelSweep.new
        expect_raises(Exception, /recursively/) do
          sweep.@lock.synchronize { sweep.queued? }
        end
      end
    {% end %}
  end

  describe ServeConnection do
    describe "#abort" do
      it "runs no log backend under the connection's lock" do
        connection = busy_lock_spec_connection
        backend = LogBackendThatTakesTheConnectionLock.new(connection)
        logging_http2_to(backend) do
          connection.abort
          select
          when message = backend.entry_message.receive
            message.should eq "HTTP/2 connection closing: streams reset"
          when timeout(5.seconds)
            fail "the close was not logged"
          end
        end
      end
    end
  end
end
