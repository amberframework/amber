require "../../spec_helper"
require "../../support/http2_test_client"

private class PreloadLinkHandler
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    context.response.headers["Link"] = "</site.css>; rel=preload; as=style"
    context.response.print "hello"
  end
end

describe "HTTP/2 server push" do
  it "returns a preload link without sending PUSH_PROMISE when the client permits push" do
    server = Amber::HTTP2::DualProtocolServer.new(PreloadLinkHandler.new, Amber::Configuration::HTTP2Config.new)
    begin
      address = server.bind_tcp("127.0.0.1", 0)
      spawn(name: "HTTP/2 preload link server") { server.listen }

      # The regular test client disables push and skips received promises.
      # Observe every server frame from the initial SETTINGS through END_STREAM.
      socket = TCPSocket.new("127.0.0.1", address.port, connect_timeout: 5.seconds)
      socket.write_timeout = 5.seconds
      socket.write(Mica::HTTP2::PREFACE)
      enable_push = Mica::HTTP2::Setting.new(Mica::HTTP2::SettingId::EnablePush, 1_u32)
      Mica::HTTP2::SettingsFrame.new([enable_push]).write(socket, max_frame_size: 16_384)
      socket.flush

      request = Mica::HPACK::Encoder.new.encode([
        Mica::HPACK::Header.new(":method", "GET"),
        Mica::HPACK::Header.new(":scheme", "http"),
        Mica::HPACK::Header.new(":authority", "localhost"),
        Mica::HPACK::Header.new(":path", "/"),
      ])
      parser = Mica::HTTP2::FrameParser.new(limits: Mica::HTTP2::FrameLimits::CLIENT, expect_preface: false)
      decoder = Mica::HPACK::Decoder.new(limits: Mica::HPACK::DecodeLimits::CLIENT)
      response = HTTP2TestClient::StreamResult.new
      has_settings_ack = false
      saw_push_promise = false

      # Bound the entire exchange even if the peer keeps sending frames.
      remaining = Bytes.new(4_096)
      deadline = Time.instant + 5.seconds
      until response.has_ended? || remaining.empty?
        timeout = deadline - Time.instant
        break unless timeout.positive?
        socket.read_timeout = timeout
        count = socket.read(remaining)
        break if count.zero?
        parser.feed(remaining[0, count]) do |frame|
          case frame
          when Mica::HTTP2::SettingsFrame
            if frame.ack?
              # Issue the GET only after Amber acknowledges ENABLE_PUSH.
              has_settings_ack.should be_false
              has_settings_ack = true
              Mica::HTTP2::HeadersFrame.new(1_u32, request, end_stream: true).write(socket, max_frame_size: 16_384)
            else
              Mica::HTTP2::SettingsFrame.new(ack: true).write(socket, max_frame_size: 16_384)
            end
            socket.flush
          when Mica::HTTP2::PushPromiseFrame
            saw_push_promise = true
          when Mica::HTTP2::HeadersFrame
            next unless frame.stream_id == 1_u32
            frame.end_headers?.should be_true
            response.list_of_headers.concat(decoder.decode(frame.field_block))
            response.has_ended = frame.end_stream?
          when Mica::HTTP2::DataFrame
            next unless frame.stream_id == 1_u32
            response.body.write(frame.data)
            response.has_ended = frame.end_stream?
          end
        end
        remaining = remaining[count..]
      end

      has_settings_ack.should be_true
      response.has_ended?.should be_true
      response.status.should eq 200
      response.header("link").should eq "</site.css>; rel=preload; as=style"
      response.body_text.should eq "hello"
      saw_push_promise.should be_false
    ensure
      socket.close if socket
      server.close
    end
  end
end
