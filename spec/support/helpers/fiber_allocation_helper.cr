require "./allocation_helper"

# Only spec programs with strict zero-byte checks need these counters.
class Fiber
  # Counts bytes requested through Crystal's allocator on this fiber.
  getter spec_requested_bytes : UInt64 = 0_u64

  # Records a request even when the collector serves it from a free list.
  def record_spec_allocation(size : LibC::SizeT) : Nil
    @spec_requested_bytes &+= size
  end
end

module GC
  # Records a scanned allocation when the runtime has a current fiber.
  def self.malloc(size : LibC::SizeT) : Void*
    Fiber.current?.try &.record_spec_allocation(size)
    previous_def
  end

  # Records a pointer-free allocation.
  def self.malloc_atomic(size : LibC::SizeT) : Void*
    Fiber.current?.try &.record_spec_allocation(size)
    previous_def
  end

  # Counts the requested size even when the buffer can grow in place.
  def self.realloc(ptr : Void*, size : LibC::SizeT) : Void*
    Fiber.current?.try &.record_spec_allocation(size)
    previous_def
  end
end

module AllocationHelper
  # Measures one block on its own fiber. Even the lowest of several process
  # totals can miss a single small allocation served from a previous refill.
  def bytes_requested_by_current_fiber(&) : UInt64
    fiber = Fiber.current
    before = fiber.spec_requested_bytes
    yield
    fiber.spec_requested_bytes &- before
  end
end
