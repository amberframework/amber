require "../../spec_helper"

describe Amber::Server::RequestTransferCodingState do
  absent = Amber::Server::RequestTransferCodingState::Absent
  chunked = Amber::Server::RequestTransferCodingState::Chunked
  invalid = Amber::Server::RequestTransferCodingState::Invalid
  missing = Amber::Server::RequestTransferCodingState::MissingFinalChunked

  describe "#after_chunked" do
    it "records one final coding" do
      absent.after_chunked.should eq chunked
    end

    context "at the boundary" do
      it "completes a previously unsupported field line" do
        missing.after_chunked.should eq chunked
      end
    end

    context "just past the boundary" do
      it "refuses a second chunked and keeps the refusal on the next line" do
        duplicate = chunked.after_chunked
        duplicate.should eq invalid
        duplicate.after_chunked.should eq invalid
        duplicate.chunked?.should be_false
      end
    end
  end

  describe "#after_field" do
    it "tracks the coding that finishes each field line" do
      first = absent.after_field("gzip")
      first.should eq missing
      final = first.after_field("Chunked")
      final.should eq chunked
      final.after_field("gzip").should eq invalid
    end

    context "at the boundary" do
      it "ignores a quoted comma before the single final chunked" do
        absent.after_field(%(ext;a="x,chunked,y", CHUNKED)).should eq chunked
      end
    end

    context "just past the boundary" do
      it "rejects an empty line after any previous coding and stays invalid" do
        {absent, missing, chunked, invalid}.each do |before|
          after_empty_line = before.after_field("")
          after_empty_line.should eq invalid
          after_empty_line.after_chunked.should eq invalid
        end
      end

      it "keeps an unfinished quote invalid even after a final coding" do
        unfinished = absent.after_field(%(ext;a="x, chunked))
        unfinished.should eq invalid
        unfinished.after_field(%(", chunked)).should eq invalid
        missing.after_field(%(ext;a="x)).should eq invalid
        absent.after_field(%(gzip, chunked, ext;a="x)).should eq invalid
      end

      it "refuses empty, repeated and non-final codings" do
        absent.after_field("").should eq invalid
        absent.after_field("chunked, chunked").should eq invalid
        absent.after_field("chunked, gzip, chunked").should eq invalid
        invalid.after_field("chunked").should eq invalid
        invalid.chunked?.should be_false
      end
    end
  end
end
