module AllocationHelper
  # The environment variable naming a file that `expect_allocation_under`
  # appends each measurement to, one tab-separated line per call:
  # `<path name>\t<bytes per call>\t<ceiling>`. Unset, nothing is written.
  ALLOCATION_RECORD_ENV = "AMBER_ALLOCATION_RECORD"

  # Returns the bytes the garbage collector handed out while the block ran.
  # Parameter-limit specs use it to prove a hostile request is rejected
  # without allocating in proportion to a number written in the request.
  def bytes_allocated_by(&) : UInt64
    before = GC.stats.total_bytes
    yield
    GC.stats.total_bytes - before
  end

  # Returns the bytes the garbage collector handed out per call of the
  # block, averaged over *calls* calls. One call runs first and is not
  # counted, so code that loads on first use (constants, lazily built
  # tables) is left out. The collector counts small objects by the block it
  # carves them from, so a single call can read a few KiB high or low;
  # averaging over many calls spreads that out.
  #
  # Raises `ArgumentError` when *calls* is below 1.
  def bytes_allocated_per_call(calls : Int32, &) : UInt64
    raise ArgumentError.new("calls must be at least 1, got #{calls}") if calls < 1

    yield
    total = bytes_allocated_by do
      calls.times { yield }
    end
    total // calls
  end

  # Measures the block with `bytes_allocated_per_call` and fails the example
  # unless the bytes per call stay below *ceiling*. The failure names
  # *path_name*, the measurement and the ceiling, and points at the spec
  # line that called this helper. Returns the measurement, and appends it to
  # the file named by `AMBER_ALLOCATION_RECORD` when that variable is set, so
  # a pull request can quote every number it measured.
  def expect_allocation_under(ceiling : UInt64, path_name : String, calls : Int32 = 64, file : String = __FILE__, line : Int32 = __LINE__, &) : UInt64
    measured = bytes_allocated_per_call(calls) { yield }
    if record_path = ENV[ALLOCATION_RECORD_ENV]?
      File.open(record_path, "a") { |record| record.puts "#{path_name}\t#{measured}\t#{ceiling}" }
    end
    unless measured < ceiling
      fail "#{path_name} allocated #{measured} bytes per call; its ceiling is #{ceiling}", file, line
    end
    measured
  end
end
