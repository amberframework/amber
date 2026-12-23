require "../../../spec_helper"

module Amber::Router::Constraints
  describe Accept do
    describe "#matches?" do
      context "at the boundary: positive weights (RFC 9110 section 12.4.2)" do
        it "allows 0.001 and 1" do
          constraint = Accept.new("application/json")
          ["0.001", "1", "1.001"].each do |weight|
            request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/json;q=#{weight}"})
            constraint.matches?(request).should be_true
          end
        end
      end

      context "just past the boundary: malformed or refused weights" do
        it "refuses zero, negative, malformed and repeated weights" do
          constraint = Accept.new("application/json")
          ["0.000", "0.0000", "-1", "abc", "", "0;q=1", "1;q=0"].each do |weight|
            request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/json;q=#{weight}"})
            constraint.matches?(request).should be_false
          end
        end
      end

      it "applies plain HTML weights before foreign parameters in either order" do
        constraint = Accept.new("text/html")
        ["text/html;level=1;q=0, text/html", "text/html, text/html;level=1;q=0"].each do |value|
          constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => value})).should be_true
        end
        ["text/html;level=1, text/html;q=0", "text/html;q=0, text/html;level=1"].each do |value|
          constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => value})).should be_false
        end
      end

      it "keeps independently weighted vendor suffixes distinct" do
        constraint = Accept.new("application/vnd.example", "v1")
        xml = "application/vnd.example.v1+xml;q=0"
        json = "application/vnd.example.v1+json"
        ["#{xml}, #{json}", "#{json}, #{xml}"].each do |value|
          constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => value})).should be_true
        end
        value = "#{xml}, #{json};q=0"
        constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => value})).should be_false
      end

      it "keeps quoted parameters intact and applies the actual weight" do
        constraint = Accept.new("text/html")
        [%q(text/html;profile="a,b"), %q(text/html;profile="a;b"), %q(text/html;profile="a\";q=0,b")].each do |entry|
          rejected = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "#{entry};q=0"})
          constraint.matches?(rejected).should be_false
          accepted = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "#{entry};q=1"})
          constraint.matches?(accepted).should be_true
        end
      end

      it "keeps a parameterized vendor suffix independent of a refused sibling" do
        constraint = Accept.new("application/vnd.example", "v1")
        xml = "application/vnd.example.v1+xml;q=0"
        json = "application/vnd.example.v1+json;profile=compact"
        ["#{xml}, #{json}", "#{json}, #{xml}"].each do |value|
          constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => value})).should be_true
        end
      end

      context "at the boundary: each versioned representation has its own weight" do
        it "keeps the first equally specific range for both bare and suffixed versions" do
          constraint = Accept.new("application/vnd.example", "v1")
          missing = HTTP::Request.new("GET", "/")
          missing.negotiated_by_accept?.should be_false
          constraint.matches?(missing).should be_false
          missing.negotiated_by_accept?.should be_true
          ["application/vnd.example.v1", "application/vnd.example.v1+json"].each do |type|
            first = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "#{type};q=0.001, #{type};q=0"})
            constraint.matches?(first).should be_true
            refused = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "#{type};q=0, #{type}"})
            refused.negotiated_by_accept?.should be_false
            constraint.matches?(refused).should be_false
            refused.negotiated_by_accept?.should be_true
            constraint.matches?(first).should be_true
          end
        end

        it "gives a bare refusal precedence over the same suffix with parameters in either order" do
          constraint = Accept.new("application/vnd.example", "v1")
          refused = "application/vnd.example.v1+JSON;q=0"
          qualified = %q(application/vnd.example.v1+json;profile="a,b";q=0.001)
          ["#{qualified}, #{refused}", "#{refused}, #{qualified}"].each do |value|
            sibling = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "#{value}, application/vnd.example.v1+xml;q=0.001"})
            constraint.matches?(sibling).should be_true
            constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => value})).should be_false
          end
        end
      end

      context "just past the boundary: a fifth distinct versioned representation" do
        it "keeps the four earlier decisions and resolves later offers by name" do
          constraint = Accept.new("application/vnd.example", "v1")
          type = "application/vnd.example.v1"
          four = "#{type};q=0, #{type}+xml;q=0, #{type}+json;q=0, #{type}+csv;q=0"
          five = "#{four}, #{type}+cbor;q=0"
          inline = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => four})
          constraint.matches?(inline).should be_false
          expect_allocation_under(16_u64, "four versioned Accept types", calls: 1_024) do
            constraint.matches?(inline)
          end
          constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "#{four}, #{type}+cbor;q=0.001"})).should be_true
          indexed = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => five})
          constraint.matches?(indexed).should be_false
          expect_allocation_under(1_024_u64, "five versioned Accept types", calls: 1_024) do
            constraint.matches?(indexed)
          end
          ["#{type}+CSV", "#{type}+CBOR", "#{type}+cbor;profile=compact"].each do |entry|
            value = "#{five}, #{entry}"
            constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => value})).should be_false
            constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "#{value}, #{type}+yaml"})).should be_true
          end
        end

        it "replaces a provisional decision for the fifth type only at higher specificity" do
          constraint = Accept.new("application/vnd.example", "v1")
          type = "application/vnd.example.v1"
          first = "#{type}+a;q=0, #{type}+b;q=0, #{type}+c;q=0, #{type}+d;q=0, #{type}+e;profile=compact"
          constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => first})).should be_true
          constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "#{first}, #{type}+E;q=0"})).should be_false
          constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => first})).should be_true
        end
      end

      it "uses the most specific weight in either order (RFC 9110 section 12.5.1)" do
        constraint = Accept.new("application/json")
        ["application/json;q=0, */*;q=1", "*/*;q=1, application/json;q=0",
         "application/json;q=0, application/*", "application/*;q=0, */*"].each do |value|
          constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => value})).should be_false
        end
        ["*/*;q=0, application/*", "application/json, application/*;q=0"].each do |value|
          constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => value})).should be_true
        end
      end

      it "matches when Accept header contains versioned media type" do
        constraint = Accept.new("application/vnd.myapp", "v1")
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/vnd.myapp.v1+json"})
        constraint.matches?(request).should be_true
      end

      it "does not match when version differs" do
        constraint = Accept.new("application/vnd.myapp", "v1")
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/vnd.myapp.v2+json"})
        constraint.matches?(request).should be_false
      end

      it "does not match when media type differs" do
        constraint = Accept.new("application/vnd.myapp", "v1")
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/vnd.other.v1+json"})
        constraint.matches?(request).should be_false
      end

      it "does not match when Accept header is missing" do
        constraint = Accept.new("application/vnd.myapp", "v1")
        request = HTTP::Request.new("GET", "/")
        constraint.matches?(request).should be_false
      end

      it "matches with different format suffixes" do
        constraint = Accept.new("application/vnd.myapp", "v1")
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/vnd.myapp.v1+xml"})
        constraint.matches?(request).should be_true
      end

      it "matches the version it names and not a longer version that starts with it" do
        constraint = Accept.new("application/vnd.myapp", "v1")
        exact = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/vnd.myapp.v1+json"})
        longer = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/vnd.myapp.v10+json"})
        constraint.matches?(exact).should be_true
        constraint.matches?(longer).should be_false
      end

      it "matches a versioned media type with no suffix" do
        constraint = Accept.new("application/vnd.myapp", "v1")
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/vnd.myapp.v1"})
        constraint.matches?(request).should be_true
      end

      it "finds the versioned media type in a list with parameters" do
        constraint = Accept.new("application/vnd.myapp", "v2")
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "text/html, Application/VND.myapp.v2+json; q=0.9"})
        constraint.matches?(request).should be_true
      end

      it "requires a suffix after +" do
        constraint = Accept.new("application/vnd.myapp", "v1")
        with_suffix = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/vnd.myapp.v1+j"})
        bare_plus = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/vnd.myapp.v1+"})
        constraint.matches?(with_suffix).should be_true
        constraint.matches?(bare_plus).should be_false
      end

      it "takes a weight above zero and refuses a weight of zero" do
        constraint = Accept.new("application/vnd.myapp", "v1")
        lowest_weight = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/vnd.myapp.v1+json;q=0.001"})
        zero_weight = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/vnd.myapp.v1+json; Q = 0.000"})
        constraint.matches?(lowest_weight).should be_true
        constraint.matches?(zero_weight).should be_false
      end

      it "does not match a wildcard range, since a client names the version it wants" do
        constraint = Accept.new("application/vnd.myapp", "v1")
        constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "*/*"})).should be_false
        constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/*"})).should be_false
      end

      it "reads the header without allocating" do
        constraint = Accept.new("application/vnd.myapp", "v2")
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "text/html;q=0.9, application/vnd.myapp.v1+json, application/vnd.myapp.v2+json;q=0.5"})
        constraint.matches?(request).should be_true
        bytes_with_checks = 0_u64
        bytes_without_checks = 0_u64
        2.times do
          GC.collect
          before = GC.stats.total_bytes
          10_000.times { constraint.matches?(request) }
          bytes_with_checks = GC.stats.total_bytes - before
          GC.collect
          before = GC.stats.total_bytes
          10_000.times { }
          bytes_without_checks = GC.stats.total_bytes - before
        end
        # One allocation takes at least 16 bytes, so fewer bytes than checks
        # means no check allocates. (The collector's own bookkeeping adds a
        # few dozen bytes now and then.)
        (bytes_with_checks.to_i64 - bytes_without_checks.to_i64).should be < 10_000
      end

      it "reads a header of many entries once, not once per entry" do
        constraint = Accept.new("application/vnd.myapp", "v1")
        # A header of a million empty entries, one per comma. The fix looks for
        # an entry's ';' inside the entry, so the whole header is read once, in a
        # few tens of milliseconds. The old code looked for ';' from each entry
        # to the end of the header, so it read the header about a million times
        # over: seconds of work. This ceiling sits far above the linear cost and
        # far below the quadratic one, so the fastest of several runs stays under
        # it even on a busy machine. The two give the same match result and the
        # same allocation, so only the time tells them apart.
        request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "," * 1_000_000})
        constraint.matches?(request).should be_false
        fastest = Array.new(6) { Time.measure { constraint.matches?(request) } }.min
        fastest.should be < 1500.milliseconds
      end

      describe "with a media type and no version" do
        it "is built from the media type alone" do
          constraint = Accept.new("application/json")
          request = HTTP::Request.new("GET", "/data", HTTP::Headers{"Accept" => "application/json"})
          constraint.matches?(request).should be_true
        end

        it "matches the media type it names and not a longer one that starts with it" do
          constraint = Accept.new("application/json")
          exact = HTTP::Request.new("GET", "/data", HTTP::Headers{"Accept" => "text/html, application/json;q=0.8"})
          longer = HTTP::Request.new("GET", "/data", HTTP::Headers{"Accept" => "application/jsonp"})
          constraint.matches?(exact).should be_true
          constraint.matches?(longer).should be_false
        end

        it "refuses a weight of zero" do
          constraint = Accept.new("application/json")
          refused = HTTP::Request.new("GET", "/data", HTTP::Headers{"Accept" => "application/json;q=0, text/html"})
          constraint.matches?(refused).should be_false
        end

        it "matches */* and the range for its own type, not a range for another type" do
          constraint = Accept.new("application/json")
          constraint.matches?(HTTP::Request.new("GET", "/data", HTTP::Headers{"Accept" => "*/*"})).should be_true
          constraint.matches?(HTTP::Request.new("GET", "/data", HTTP::Headers{"Accept" => "text/html, application/*;q=0.2"})).should be_true
          constraint.matches?(HTTP::Request.new("GET", "/data", HTTP::Headers{"Accept" => "text/*"})).should be_false
          constraint.matches?(HTTP::Request.new("GET", "/data", HTTP::Headers{"Accept" => "*/*;q=0"})).should be_false
        end

        it "does not match a type with a suffix" do
          constraint = Accept.new("application/json")
          constraint.matches?(HTTP::Request.new("GET", "/data", HTTP::Headers{"Accept" => "application/ld+json"})).should be_false
        end

        it "does not match when the Accept header is missing" do
          constraint = Accept.new("application/json")
          constraint.matches?(HTTP::Request.new("GET", "/data")).should be_false
        end
      end

      context "just past the boundary: a quality parameter without a value" do
        it "refuses a bare q before or after a positive weight on an ordinary route" do
          constraint = Accept.new("application/json")
          ["q;q=1", "q=1;q", " Q ;q=1", "q=1;Q", "q"].each do |parameters|
            request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/json;#{parameters}"})
            request.negotiated_by_accept?.should be_false
            constraint.matches?(request).should be_false
            request.negotiated_by_accept?.should be_true
          end
          ["application/json", "application/json;q=1", "application/json;query=x;q=1"].each do |value|
            constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => value})).should be_true
          end
        end

        it "refuses the malformed versioned range and preserves its independently weighted sibling" do
          constraint = Accept.new("application/vnd.example", "v1")
          json = "application/vnd.example.v1+json"
          xml = "application/vnd.example.v1+xml;q=1"
          ["q;q=1", "q=1;q", "Q;q=1", "q=1;Q", "q"].each do |parameters|
            invalid = "#{json};#{parameters}"
            constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => invalid})).should be_false
            constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "#{invalid}, #{xml}"})).should be_true
          end
          constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "#{json};q=1"})).should be_true
        end
      end

      context "at the boundary: one consistent positive weight per media range" do
        it "keeps equal thousandths and refuses different positive weights despite a wildcard" do
          constraint = Accept.new("application/json")
          ["q=1", "q=0.001;q=0.001", "q=0.5;Q=0.500", "q=1;q=1"].each do |parameters|
            request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/json;#{parameters}"})
            constraint.matches?(request).should be_true
          end
          ["q=0.5;q=1", "Q=1;q=0.5", "q=0.001;q=0.002", "q=1;q=0.5;q=1"].each do |parameters|
            request = HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "application/json;#{parameters}, */*"})
            constraint.matches?(request).should be_false
          end
        end
      end

      context "just past the boundary: conflicting positive weights on a versioned range" do
        it "refuses either order and preserves the independent XML sibling" do
          constraint = Accept.new("application/vnd.example", "v1")
          json = "application/vnd.example.v1+json"
          xml = "application/vnd.example.v1+xml;q=0.001"
          ["q=1", "q=0.5;q=0.500"].each do |parameters|
            constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "#{json};#{parameters}"})).should be_true
          end
          ["q=0.5;q=1", "q=1;q=0.5"].each do |parameters|
            invalid = "#{json};#{parameters}"
            constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => invalid})).should be_false
            constraint.matches?(HTTP::Request.new("GET", "/", HTTP::Headers{"Accept" => "#{invalid}, #{xml}"})).should be_true
          end
        end
      end
    end
  end
end

describe Amber::Support::AcceptHeader do
  describe ".vary_by_accept" do
    it "appends Accept to existing field names" do
      headers = HTTP::Headers{"Vary" => "Origin"}
      Amber::Support::AcceptHeader.vary_by_accept(headers)
      headers["Vary"].should eq "Origin, Accept"
    end

    context "at the boundary: no prior Vary" do
      it "sets the field once across multiple selection steps" do
        headers = HTTP::Headers.new
        Amber::Support::AcceptHeader.vary_by_accept(headers)
        Amber::Support::AcceptHeader.vary_by_accept(headers)
        headers["Vary"].should eq "Accept"
      end
    end

    context "just past the boundary: wildcard or equivalent field already present" do
      it "refuses to append a redundant field" do
        ["*", "aCcEpT"].each do |value|
          headers = HTTP::Headers{"Vary" => value}
          Amber::Support::AcceptHeader.vary_by_accept(headers)
          headers["Vary"].should eq value
          headers["Vary"].includes?(',').should be_false
        end
      end
    end
  end
end
