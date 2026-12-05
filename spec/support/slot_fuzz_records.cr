# The bodies several writers of one response write in the request slot
# fuzz (design AC12, review 1, finding M1): writer *w* writes records
# `<w:k:payload>` for k in `0...RECORDS_PER_WRITER`, each in one call, so a
# body is correct exactly when it is every writer's records, each whole and
# each writer's in order, interleaved in any order.
module SlotFuzzRecords
  RECORDS_PER_WRITER = 6

  # The payload size of record *index* of *writer*; record 2 of writer 0 is
  # larger than any slot buffer, so it goes straight to the connection.
  def self.record_length(secret : String, writer : Int32, index : Int32) : Int32
    return 20_000 if writer == 0 && index == 2
    1 + (secret.byte_at(index % secret.bytesize).to_i32 * 131 + writer * 977 + index * 61) % 2_500
  end

  def self.record(secret : String, writer : Int32, index : Int32) : String
    length = record_length(secret, writer, index)
    payload = (secret * (length // secret.bytesize + 1)).byte_slice(0, length)
    "<#{writer}:#{index}:#{payload}>"
  end

  # The bytes all *writers* write together.
  def self.total_bytesize(secret : String, writers : Int32) : Int32
    (0...writers).sum { |writer| (0...RECORDS_PER_WRITER).sum { |index| record(secret, writer, index).bytesize } }
  end

  # Writes writer *writer*'s records to *io*, one call each, calling the
  # block after each.
  def self.write_records(io : IO, secret : String, writer : Int32, &) : Nil
    RECORDS_PER_WRITER.times do |index|
      io.write(record(secret, writer, index).to_slice)
      yield
    end
  end

  # Returns `nil` when *body* is exactly the records of *writers* writers of
  # *secret*, or what is wrong with it.
  def self.mismatch(secret : String, writers : Int32, body : String) : String?
    list_of_next_indexes = Array.new(writers, 0)
    offset = 0
    while offset < body.bytesize
      return "no record starts at byte #{offset}" unless body.byte_at(offset) == '<'.ord
      record_end = body.byte_index('>'.ord, offset)
      return "the record at byte #{offset} never ends" unless record_end
      parts = body.byte_slice(offset + 1, record_end - offset - 1).split(':', 3)
      return "malformed record at byte #{offset}" unless parts.size == 3
      writer = parts[0].to_i?
      index = parts[1].to_i?
      return "unknown writer in the record at byte #{offset}" unless writer && index && writer.in?(0...writers)
      return "writer #{writer}'s record #{index} came where #{list_of_next_indexes[writer]} was due" unless index == list_of_next_indexes[writer]
      return "writer #{writer}'s record #{index} carries other bytes" unless record(secret, writer, index) == body.byte_slice(offset, record_end - offset + 1)
      list_of_next_indexes[writer] += 1
      offset = record_end + 1
    end
    missing = list_of_next_indexes.index { |count| count != RECORDS_PER_WRITER }
    return "writer #{missing} wrote #{list_of_next_indexes[missing]} of #{RECORDS_PER_WRITER} records" if missing
    nil
  end
end
