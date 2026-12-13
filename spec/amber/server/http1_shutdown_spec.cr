require "../../spec_helper"

describe Amber::Server::RequestSlotSource do
  describe "#http1_closing?" do
    it "keeps shutdown requested across a repeated close" do
      shutdown = Amber::Server::HTTP1Shutdown.new
      source = Amber::Server::RequestSlotSource.new(nil, 4096, http1_shutdown: shutdown)
      shutdown.requested?.should be_false
      source.http1_closing?.should be_false
      shutdown.request
      shutdown.requested?.should be_true
      source.http1_closing?.should be_true
      shutdown.request
      shutdown.requested?.should be_true
      source.http1_closing?.should be_true
    end

    context "at the boundary: the processor requests shutdown" do
      it "reaches both active sources and a source created after shutdown" do
        shutdown = Amber::Server::HTTP1Shutdown.new
        first = Amber::Server::RequestSlotSource.new(nil, 4096, http1_shutdown: shutdown)
        second = Amber::Server::RequestSlotSource.new(nil, 4096, http1_shutdown: shutdown)
        first.http1_closing?.should be_false
        second.http1_closing?.should be_false
        shutdown.request
        first.http1_closing?.should be_true
        second.http1_closing?.should be_true
        later = Amber::Server::RequestSlotSource.new(nil, 4096, http1_shutdown: shutdown)
        later.http1_closing?.should be_true
      end
    end

    context "just past the boundary: a different processor or no HTTP/1 owner" do
      it "keeps another processor and a detached buffer source independent" do
        shutdown = Amber::Server::HTTP1Shutdown.new
        other = Amber::Server::HTTP1Shutdown.new
        independent = Amber::Server::RequestSlotSource.new(nil, 4096, http1_shutdown: other)
        detached = Amber::Server::RequestSlotSource.new(nil, 4096)
        independent.http1_closing?.should be_false
        detached.http1_closing?.should be_false
        shutdown.request
        independent.http1_closing?.should be_false
        detached.http1_closing?.should be_false
        other.request
        independent.http1_closing?.should be_true
        detached.http1_closing?.should be_false
      end
    end
  end
end
