require "../../spec_helper"

private class AnsweringOk
  include HTTP::Handler

  def call(context : HTTP::Server::Context) : Nil
    context.response.print "ok"
  end
end

private def answering_ok : HTTP::Handler
  AnsweringOk.new
end

# Waits up to two seconds for *limit* to hold *count* connections.
private def wait_for_open_connections(limit : Amber::Server::ConnectionLimit, count : Int32) : Nil
  200.times do
    return if limit.open_connection_count == count
    sleep 10.milliseconds
  end
  limit.open_connection_count.should eq count
end

# Sends one keep-alive request on *socket* and returns the response.
private def keep_alive_request(socket : TCPSocket) : HTTP::Client::Response
  socket << "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
  socket.flush
  HTTP::Client::Response.from_io(socket)
end

describe Amber::Server::ConnectionLimit do
  it "counts the slots taken and given back" do
    limit = Amber::Server::ConnectionLimit.new(2)
    limit.take_slot.should be_true
    limit.take_slot.should be_true
    limit.open_connection_count.should eq 2
    limit.give_back_slot
    limit.open_connection_count.should eq 1
  end

  it "makes take_slot wait while every slot is taken, until one is given back" do
    limit = Amber::Server::ConnectionLimit.new(1)
    limit.take_slot.should be_true
    taken = Channel(Bool).new(1)
    spawn { taken.send(limit.take_slot) }

    select
    when taken.receive
      fail "take_slot returned while the only slot was taken"
    when timeout(100.milliseconds)
    end

    limit.give_back_slot
    select
    when result = taken.receive
      result.should be_true
    when timeout(2.seconds)
      fail "take_slot still waited after a slot was given back"
    end
  end

  it "returns false from a waiting take_slot once stopped" do
    limit = Amber::Server::ConnectionLimit.new(1)
    limit.take_slot
    taken = Channel(Bool).new(1)
    spawn { taken.send(limit.take_slot) }
    sleep 20.milliseconds
    limit.stop

    select
    when result = taken.receive
      result.should be_false
    when timeout(2.seconds)
      fail "take_slot still waited after stop"
    end
  end

  it "refuses a limit below 1" do
    expect_raises(ArgumentError, /at least 1/) { Amber::Server::ConnectionLimit.new(0) }
  end
end

describe Amber::Server::HTTPServerWithConnectionLimit do
  it "serves at most max_connections at once and the next one when a connection closes" do
    limit = Amber::Server::ConnectionLimit.new(2)
    server = Amber::Server::HTTPServerWithConnectionLimit.new(answering_ok, Amber::Configuration::HTTP2Config.new, limit)
    address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true)
    spawn { server.listen }
    list_of_sockets = [] of TCPSocket
    begin
      2.times do
        socket = TCPSocket.new("127.0.0.1", address.port)
        list_of_sockets << socket
        keep_alive_request(socket).body.should eq "ok"
      end
      wait_for_open_connections(limit, 2)

      waiting_socket = TCPSocket.new("127.0.0.1", address.port)
      list_of_sockets << waiting_socket
      waiting_socket << "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
      waiting_socket.flush
      waiting_socket.read_timeout = 300.milliseconds
      expect_raises(IO::TimeoutError) { waiting_socket.gets }

      list_of_sockets.first.close
      waiting_socket.read_timeout = 5.seconds
      HTTP::Client::Response.from_io(waiting_socket).body.should eq "ok"
      limit.open_connection_count.should eq 2
    ensure
      list_of_sockets.each { |socket| socket.close unless socket.closed? }
      server.close
    end
  end

  it "lets listen return when it closes while every slot is taken" do
    limit = Amber::Server::ConnectionLimit.new(1)
    server = Amber::Server::HTTPServerWithConnectionLimit.new(answering_ok, Amber::Configuration::HTTP2Config.new, limit)
    address = Amber::Server.bind_tcp_listener(server, "127.0.0.1", 0, false, true)
    listen_returned = Channel(Nil).new(1)
    spawn do
      server.listen
      listen_returned.send(nil)
    end
    held_socket = TCPSocket.new("127.0.0.1", address.port)
    waiting_socket = TCPSocket.new("127.0.0.1", address.port)
    begin
      keep_alive_request(held_socket).body.should eq "ok"
      wait_for_open_connections(limit, 1)
      sleep 50.milliseconds

      server.close
      held_socket.close
      select
      when listen_returned.receive
      when timeout(5.seconds)
        fail "listen did not return after close"
      end
    ensure
      held_socket.close unless held_socket.closed?
      waiting_socket.close
    end
  end
end

describe Amber::Server do
  describe "#build_http_server" do
    it "limits connections to server.max_connections" do
      server = Amber::Server.instance.build_http_server(3_000, Amber::Configuration::HTTP2Config.new)
      server.should be_a Amber::Server::HTTPServerWithConnectionLimit
      server.as(Amber::Server::HTTPServerWithConnectionLimit).connection_limit.max_connections.should eq 3_000
    end

    it "builds a server with no limit when server.max_connections is 0" do
      Amber::Server.instance.build_http_server(0, Amber::Configuration::HTTP2Config.new).class.should eq Amber::HTTP2::DualProtocolServer
    end
  end
end
