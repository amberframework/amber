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
  # when the block allocates at all (see `DEFAULT_CALLS` for how many that
  # takes to catch one 16-byte object per call).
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

  # The most bytes one collector refill counts for small objects: 8 KiB, the
  # largest refill decision 0061's probes read on any supported compiler.
  LARGEST_REFILL_BYTESIZE = 8_192_u64

  # The smallest object a measurement at `DEFAULT_CALLS` must catch: one new
  # 16-byte object per call.
  SMALLEST_CAUGHT_OBJECT_BYTESIZE = 16_u64

  # The calls per sample `expect_allocation_under` measures when its caller
  # names none (decision 0061).
  #
  # The collector counts small objects when it refills its free list, not one
  # by one, so a sample can start with up to `LARGEST_REFILL_BYTESIZE`
  # already counted before it and read that much less than it allocated
  # (`.worst_case_bytes_per_call`); it never reads more than one refill over.
  # For one 16-byte object per call to still fail an 8-byte ceiling (the
  # helper fails a reading `>= ceiling`), the worst case must read at least
  # half the object:
  #
  #     (calls * 16 - 8_192) // calls >= 8, so calls >= 2 * 8_192 / 16 = 1_024
  #
  # 1,024 reads exactly 8 with nothing to spare, so the default is three
  # refills' worth of such objects, 3 * 8_192 / 16 = 1_536: its worst case
  # reads 10 bytes per call. More calls only lower the worst over-read,
  # object size + 8_192 / calls, so a block whose true cost is under its
  # ceiling cannot fail at this default where it passed at a smaller one; a
  # block over its ceiling that passed only by reading low can now fail.
  DEFAULT_CALLS = (3_u64 * LARGEST_REFILL_BYTESIZE // SMALLEST_CAUGHT_OBJECT_BYTESIZE).to_i32

  # Returns the fewest bytes per call a sample of *calls* calls can read for
  # a block that allocates *object_bytesize* bytes per call, when the sample
  # starts with a whole `LARGEST_REFILL_BYTESIZE` refill already counted:
  # 0 when the sample allocates no more than one refill.
  def self.worst_case_bytes_per_call(calls : UInt64, object_bytesize : UInt64) : UInt64
    sample_bytesize = calls * object_bytesize
    return 0_u64 if sample_bytesize <= LARGEST_REFILL_BYTESIZE
    (sample_bytesize - LARGEST_REFILL_BYTESIZE) // calls
  end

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
