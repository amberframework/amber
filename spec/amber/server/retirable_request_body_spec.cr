require "../../spec_helper"

private def retirable_body(text : String = "abc") : Amber::Server::RetirableRequestBody
  Amber::Server::RetirableRequestBody.new(IO::Memory.new(text))
end

describe Amber::Server::RetirableRequestBody do
  describe "#read" do
    it "reads the wrapped body" do
      body = retirable_body
      body.gets_to_end.should eq "abc"
    end

    context "at the boundary: the last read before the body retires" do
      it "still reaches the wrapped body" do
        body = retirable_body
        buffer = Bytes.new(3)
        body.read(buffer).should eq 3
        body.retired?.should be_false
        body.retire
        body.retired?.should be_true
      end
    end

    context "just past the boundary: the first read after the body retires" do
      it "raises IO::Error and leaves the wrapped body unread" do
        body = retirable_body
        body.retire
        expect_raises(IO::Error, "request has finished") { body.read(Bytes.new(1)) }
        body.wrapped_body.gets_to_end.should eq "abc"
      end
    end
  end

  describe "#peek" do
    it "peeks at the wrapped body" do
      body = retirable_body
      body.peek.should_not(be_nil).should eq "abc".to_slice
    end

    context "at the boundary: a peek before the body retires" do
      it "still reaches the wrapped body" do
        body = retirable_body
        body.peek.should_not(be_nil).size.should eq 3
        body.retire
      end
    end

    context "just past the boundary: a peek after the body retires" do
      it "raises IO::Error" do
        body = retirable_body
        body.retire
        expect_raises(IO::Error, "request has finished") { body.peek }
      end
    end
  end

  describe "#skip" do
    it "skips bytes of the wrapped body" do
      body = retirable_body
      body.skip(2)
      body.gets_to_end.should eq "c"
    end

    context "at the boundary: a skip before the body retires" do
      it "skips to the last byte" do
        body = retirable_body
        body.skip(3)
        body.wrapped_body.gets_to_end.should eq ""
      end
    end

    context "just past the boundary: a skip after the body retires" do
      it "raises IO::Error and skips nothing" do
        body = retirable_body
        body.retire
        expect_raises(IO::Error, "request has finished") { body.skip(1) }
        body.wrapped_body.gets_to_end.should eq "abc"
      end
    end
  end

  describe "#skip_to_end" do
    it "skips the rest of the wrapped body" do
      body = retirable_body
      body.skip_to_end
      body.wrapped_body.gets_to_end.should eq ""
    end

    context "at the boundary: a skip to the end before the body retires" do
      it "consumes the wrapped body" do
        body = retirable_body
        body.skip_to_end
        body.retire
        body.retired?.should be_true
      end
    end

    context "just past the boundary: a skip to the end after the body retires" do
      it "raises IO::Error and leaves the wrapped body unread" do
        body = retirable_body
        body.retire
        expect_raises(IO::Error, "request has finished") { body.skip_to_end }
        body.wrapped_body.gets_to_end.should eq "abc"
      end
    end
  end

  describe "#write" do
    it "raises IO::Error: a request body is read only" do
      expect_raises(IO::Error, "Can't write to a request body") { retirable_body.write("x".to_slice) }
    end

    context "at the boundary: an empty slice" do
      it "raises IO::Error as well" do
        expect_raises(IO::Error, "Can't write to a request body") { retirable_body.write(Bytes.empty) }
      end
    end

    context "just past the boundary: a retired body" do
      it "raises IO::Error and the wrapped body is unchanged" do
        body = retirable_body
        body.retire
        expect_raises(IO::Error, "Can't write to a request body") { body.write("x".to_slice) }
        body.wrapped_body.gets_to_end.should eq "abc"
      end
    end
  end
end

describe Amber::Server::RetiredIO do
  describe "#read" do
    it "raises IO::Error: the request has finished" do
      expect_raises(IO::Error, "request this response belonged to has finished") do
        Amber::Server::RetiredIO::INSTANCE.read(Bytes.new(4))
      end
    end

    context "at the boundary: an empty slice" do
      it "raises IO::Error instead of returning 0" do
        expect_raises(IO::Error, "has finished") { Amber::Server::RetiredIO::INSTANCE.read(Bytes.empty) }
      end
    end

    context "just past the boundary: a one-byte slice" do
      it "raises IO::Error" do
        expect_raises(IO::Error, "has finished") { Amber::Server::RetiredIO::INSTANCE.read(Bytes.new(1)) }
        Amber::Server::RetiredIO::INSTANCE.closed?.should be_true
      end
    end
  end

  describe "#write" do
    it "raises IO::Error: the request has finished" do
      expect_raises(IO::Error, "request this response belonged to has finished") do
        Amber::Server::RetiredIO::INSTANCE.write("late bytes".to_slice)
      end
    end

    context "at the boundary: an empty slice" do
      it "raises IO::Error" do
        expect_raises(IO::Error, "has finished") { Amber::Server::RetiredIO::INSTANCE.write(Bytes.empty) }
      end
    end

    context "just past the boundary: a one-byte slice" do
      it "raises IO::Error" do
        expect_raises(IO::Error, "has finished") { Amber::Server::RetiredIO::INSTANCE.write(Bytes.new(1)) }
      end
    end
  end
end
