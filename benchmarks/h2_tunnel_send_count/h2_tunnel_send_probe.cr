# Counters for benchmarks/h2_tunnel_send_count.cr, required before anything
# else so every `Sync::Mutex#lock` and every memory copy is counted. It
# counts only inside `H2TunnelSendProbe.measure`, in the fiber that called
# it, so the reader, the client and other fibers are left out.
module H2TunnelSendProbe
  # The fiber `measure` counts in; nil outside a measurement.
  class_property measured_fiber : Fiber? = nil
  # The payload being sent: a copy counts when the bytes it moves hold the
  # whole payload, so copies of the frame around it count and copies of
  # ciphertext, keys or small headers do not.
  class_property payload = Bytes.empty
  # The server socket's own mutexes (Beryl's), counted apart.
  class_property list_of_socket_mutexes = [] of Sync::Mutex

  class_getter lock_count = 0_i64
  class_getter socket_lock_count = 0_i64
  class_getter payload_copy_count = 0_i64
  @@is_counting = false

  def self.reset : Nil
    @@lock_count = 0_i64
    @@socket_lock_count = 0_i64
    @@payload_copy_count = 0_i64
  end

  # Counts what the block does in the calling fiber.
  def self.measure(& : -> _) : Nil
    @@measured_fiber = Fiber.current
    begin
      yield
    ensure
      @@measured_fiber = nil
    end
  end

  def self.measuring? : Bool
    fiber = @@measured_fiber
    !@@is_counting && !fiber.nil? && fiber.same?(Fiber.current)
  end

  def self.count_lock(mutex : Sync::Mutex) : Nil
    return unless measuring?
    @@is_counting = true
    if @@list_of_socket_mutexes.any?(&.same?(mutex))
      @@socket_lock_count += 1
    else
      @@lock_count += 1
    end
  ensure
    @@is_counting = false
  end

  def self.count_copy(source : Pointer(UInt8), bytesize : Int) : Nil
    return unless measuring?
    payload = @@payload
    return if payload.empty? || bytesize < payload.size
    @@is_counting = true
    moved = Slice.new(source, bytesize, read_only: true)
    last_start = moved.size - payload.size
    (0..last_start).each do |start|
      if moved[start, payload.size] == payload
        @@payload_copy_count += 1
        break
      end
    end
  ensure
    @@is_counting = false
  end
end

class Sync::Mutex
  def lock : Nil
    H2TunnelSendProbe.count_lock(self)
    previous_def
  end
end

struct Pointer(T)
  protected def copy_from_impl(source : Pointer(T), count : Int)
    H2TunnelSendProbe.count_copy(source.as(UInt8*), count * sizeof(T))
    previous_def
  end

  protected def move_from_impl(source : Pointer(T), count : Int)
    H2TunnelSendProbe.count_copy(source.as(UInt8*), count * sizeof(T))
    previous_def
  end
end
