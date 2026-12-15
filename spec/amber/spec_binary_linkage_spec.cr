require "../spec_helper"

# Reads how many symbol version definitions an ELF executable carries, from
# the dynamic section that `readelf -dW` prints.
private module VersionDefinitionCount
  # The highest version index the 15 bits of `.gnu.version` can hold.
  LARGEST_VERSION_INDEX = 0x7fff_u32

  # Returns the VERDEFNUM value, 0 when the section has no such entry, or
  # nil when the entry is there but its value is not a count.
  def self.in(dynamic_section : String) : UInt32?
    dynamic_section.each_line do |line|
      next unless line.includes?("(VERDEFNUM)")
      return line.split.last.to_u32?
    end
    0_u32
  end

  def self.of(executable : String) : UInt32?
    output = IO::Memory.new
    status = Process.run("readelf", ["-dW", executable], output: output, error: Process::Redirect::Inherit)
    raise "readelf -dW #{executable} failed: #{status}" unless status.success?
    self.in(output.to_s)
  end
end

describe "the spec binary's symbol versions" do
  {% if flag?(:linux) %}
    # Crystal before 1.23 writes `*Receiver@Owner#method` symbols, which GNU
    # ld exports as version definitions; past LARGEST_VERSION_INDEX of them
    # the binary does not start (spec/support/link_without_exported_symbols.cr).
    it "defines no symbol versions, so the suite can grow without the loader failing" do
      executable = Process.executable_path || raise "the spec binary cannot find its own path"
      VersionDefinitionCount.of(executable).should eq(0_u32)
    end
  {% end %}

  it "reads no version definitions from a dynamic section without VERDEFNUM" do
    VersionDefinitionCount.in(<<-READELF).should eq(0_u32)
       0x0000000000000001 (NEEDED)             Shared library: [libc.so.6]
       0x000000006ffffffe (VERNEED)            0x1a2b0
      READELF
  end

  it "reads the largest count that still fits a version index" do
    VersionDefinitionCount.in(" 0x000000006ffffffd (VERDEFNUM)          32767\n")
      .should eq(VersionDefinitionCount::LARGEST_VERSION_INDEX)
  end

  it "reads a count one past the largest version index" do
    VersionDefinitionCount.in(" 0x000000006ffffffd (VERDEFNUM)          32768\n")
      .should eq(VersionDefinitionCount::LARGEST_VERSION_INDEX + 1)
  end

  it "refuses a VERDEFNUM value that is not a count" do
    VersionDefinitionCount.in(" 0x000000006ffffffd (VERDEFNUM)          -1\n").should be_nil
  end
end
