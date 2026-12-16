require "../../spec_helper"

module Amber
  module Router
    describe Scope do
      describe "#push" do
        it "register a scope" do
          scope = Scope.new

          stack = scope.push "foo"
          stack.should eq(["foo"])

          stack = scope.push "bar"
          stack.should eq(["foo", "bar"])
        end
      end

      describe "#pop" do
        it "throw exception on empty stack" do
          scope = Scope.new

          expect_raises(IndexError, "Index out of bounds") { scope.pop }
        end

        it "remove one scope level" do
          scope = Scope.new
          scope.push "foo"

          scope.pop.should eq("foo")
        end
      end

      describe "#to_s" do
        it "return empty string on empty scope" do
          Scope.new.to_s.should eq("")
        end

        it "return scope with one element" do
          scope = Scope.new
          scope.push("/foo")

          scope.to_s.should eq("/foo")
        end

        it "return scope with multiples elements" do
          scope = Scope.new
          scope.push("/foo")
          scope.push("/bar")

          scope.to_s.should eq("/foo/bar")
        end
      end

      describe "#dup" do
        it "returns an independent copy of the current scope stack" do
          scope = Scope.new
          scope.push("/admin")
          snapshot = scope.dup
          scope.pop

          snapshot.to_s.should eq("/admin")
          scope.to_s.should eq("")
        end

        context "at the boundary: empty and nested scopes" do
          it "snapshots an empty scope and a nested scope with identical output" do
            empty_scope = Scope.new
            empty_scope.dup.to_s.should eq("")

            scope = Scope.new
            scope.push("/api")
            scope.push("/v1")
            scope.dup.to_s.should eq("/api/v1")
          end
        end

        context "just past the boundary: popping past the snapshot stack depth" do
          it "keeps the snapshot isolated from original mutations and raises IndexError when popped empty" do
            scope = Scope.new
            scope.push("/api")
            scope.push("/v1")

            snapshot = scope.dup
            scope.pop
            scope.pop
            scope.push("/other")

            snapshot.to_s.should eq("/api/v1")
            snapshot.pop.should eq("/v1")
            snapshot.pop.should eq("/api")
            expect_raises(IndexError, "Index out of bounds") { snapshot.pop }
          end
        end
      end
    end
  end
end
