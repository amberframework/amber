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

  # The number of samples `bytes_allocated_per_call` takes; it keeps the
  # smallest.
  MEASUREMENT_SAMPLES = 5_u8

  # Returns the bytes the garbage collector handed out per call of the
  # block. One call runs first and is not counted, so code that loads on
  # first use (constants, lazily built tables) is left out. Then the block
  # runs *calls* times in each of `MEASUREMENT_SAMPLES` samples, and the
  # smallest sample, divided by *calls*, is returned.
  #
  # The collector's byte count covers the whole process, so an allocation
  # another fiber or thread makes during a sample lands in that sample. Such
  # noise only ever adds bytes, so the smallest sample is the block's own
  # cost. The collector also counts small objects by the block of memory it
  # refills them from, so a sample of a few small objects can read 0 or a
  # few KiB: give *calls* enough that one sample allocates well over 8 KiB
  # when the block allocates at all (see `DEFAULT_CALLS` for what one
  # 16-byte object per call reads on each compiler).
  #
  # Raises `ArgumentError` when *calls* is below 1.
  def bytes_allocated_per_call(calls : Int32, &) : UInt64
    raise ArgumentError.new("calls must be at least 1, got #{calls}") if calls < 1

    yield
    fewest_bytes = UInt64::MAX
    MEASUREMENT_SAMPLES.times do
      sample_bytes = bytes_allocated_by do
        calls.times { yield }
      end
      fewest_bytes = sample_bytes if sample_bytes < fewest_bytes
    end
    fewest_bytes // calls
  end

  # The calls per sample `expect_allocation_under` measures when its caller
  # names none (decision 0061).
  #
  # The collector counts small objects by the memory it refills them from,
  # not one by one, so one 16-byte object per call does not read a steady 16
  # bytes per call. Probes of that block (the least of 5 samples, 80
  # readings per count, decision 0061) read: on crystal-alpha, 0 at 384
  # calls and below, 15 to 16 at 512, 10 at 768; on Crystal 1.22.1 and
  # 1.20.0, 10 at 384, 15 to 16 at 512 and 768. 768 calls allocate 12,288
  # bytes per sample, more than one 8 KiB refill, so every reading at 768
  # was at least 10 bytes per call. A ceiling therefore catches a new
  # 16-byte object per call at 8 bytes; at 16 it would let some readings
  # through.
  DEFAULT_CALLS = 768

  # Measures the block with `bytes_allocated_per_call` and fails the example
  # unless the bytes per call stay below *ceiling*. The failure names
  # *path_name*, the measurement and the ceiling, and points at the spec
  # line that called this helper. Returns the measurement, and appends it to
  # the file named by `AMBER_ALLOCATION_RECORD` when that variable is set, so
  # a pull request can quote every number it measured.
  def expect_allocation_under(ceiling : UInt64, path_name : String, calls : Int32 = DEFAULT_CALLS, file : String = __FILE__, line : Int32 = __LINE__, &) : UInt64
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
