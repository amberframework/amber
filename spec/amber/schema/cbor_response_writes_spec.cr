require "../../spec_helper"

# A response output that counts the writes that reach it.
private class CountedOutput < IO
  getter writes = 0_u32
  getter written = IO::Memory.new

  def read(slice : Bytes) : NoReturn
    raise IO::Error.new("write-only")
  end

  def write(slice : Bytes) : Nil
    @writes += 1_u32
    @written.write(slice)
  end
end

private class CBORNoteController < Amber::Controller::Base
  def show : Nil
    respond_with({title: "latest", votes: 3, tags: ["mobile", "priority"]}, format: :cbor)
  end

  def no_content : Nil
    respond_with(nil, format: :cbor)
  end

  def validated : Nil
    render_validated({"votes" => JSON::Any.new(3_i64)})
  end
end

describe "CBOR writes to a response's output" do
  it "hands a short response to its output in one write" do
    context = create_context(HTTP::Request.new("GET", "/notes/latest"))
    output = CountedOutput.new
    context.response.output = output
    controller = CBORNoteController.new(context)
    controller.run_before_filter(:show)
    controller.show

    output.writes.should eq 1_u32
    context.response.headers["Content-Length"].should eq output.written.size.to_s
    Amber::Schema::CBOR.decode_object(output.written.rewind).should eq({
      "title" => JSON::Any.new("latest"),
      "votes" => JSON::Any.new(3_i64),
      "tags"  => JSON::Any.new([JSON::Any.new("mobile"), JSON::Any.new("priority")]),
    })
  end

  it "hands an answer without data and one of render_validated to the output in one write" do
    {"no_content" => Bytes[0xa0], "validated" => Bytes[0xa1, 0x65, 0x76, 0x6f, 0x74, 0x65, 0x73, 0x03]}.each do |action, wire|
      context = create_context(HTTP::Request.new("GET", "/notes/latest", HTTP::Headers{"Accept" => "application/cbor"}))
      output = CountedOutput.new
      context.response.output = output
      controller = CBORNoteController.new(context)
      if action == "validated"
        controller.run_before_filter(:validated)
        controller.validated
      else
        controller.run_before_filter(:no_content)
        controller.no_content
      end

      output.writes.should eq 1_u32
      output.written.to_slice.should eq wire
      context.response.headers["Content-Type"].should eq "application/cbor"
      context.response.headers["Content-Length"].should eq wire.size.to_s
    end
  end
end
