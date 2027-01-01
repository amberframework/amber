require "../../spec_helper"

module Amber::Router
  private module WindowsUploadDirectory
    {% if flag?(:win32) %}
      # Uses Windows descriptors in memory so that changing only the owner
      # needs no administrative privilege. SY is S-1-5-18 and LS is S-1-5-19.
      def self.check_descriptor_for_spec(access : String, attributes : UInt32 = 0x10_u32) : Bool
        user = Crystal::System.sid_from_s("S-1-5-18")
        fail "Windows could not convert the test SID" if user.null?
        begin
          converted = false
          accepted = with_descriptor(access) do |descriptor|
            converted = true
            private_access?(attributes, descriptor, user)
          end
          fail "Windows could not convert #{access}" unless converted
          accepted
        ensure
          LibC.LocalFree(user)
        end
      end
    {% end %}
  end

  describe WindowsUploadDirectory do
    describe ".accepts?" do
      it "accepts only a real directory owned by this user with one grant to this user" do
        # All three yes/no facts and every value of the ACL's 16-bit entry count.
        accepted = 0_u32
        8_u8.times do |facts|
          directory = facts.bits_set?(1_u8)
          owner = facts.bits_set?(2_u8)
          grant = facts.bits_set?(4_u8)
          (0_u16..UInt16::MAX).each do |entries|
            next unless WindowsUploadDirectory.accepts?(real_directory: directory,
                          current_owner: owner, entry_count: entries, user_grant: grant)
            {directory, owner, entries, grant}.should eq({true, true, 1_u16, true})
            accepted += 1_u32
          end
        end
        accepted.should eq 1_u32
      end

      context "at the boundary: one grant" do
        it "accepts the grant for the current owner" do
          WindowsUploadDirectory.accepts?(real_directory: true,
            current_owner: true, entry_count: 1_u16, user_grant: true).should be_true
        end
      end

      context "just past the boundary: zero or two entries" do
        it "refuses an empty list and an extra grant" do
          WindowsUploadDirectory.accepts?(real_directory: true,
            current_owner: true, entry_count: 0_u16, user_grant: false).should be_false
          WindowsUploadDirectory.accepts?(real_directory: true,
            current_owner: true, entry_count: 2_u16, user_grant: true).should be_false
        end
      end
    end

    {% if flag?(:win32) %}
      context "at the boundary: one protected Windows grant" do
        it "accepts the owner and a grant covering the directory and its files" do
          WindowsUploadDirectory.check_descriptor_for_spec("O:SYD:P(A;OICI;FA;;;SY)").should be_true
        end
      end

      context "just past the boundary: a single fact changes" do
        it "refuses a missing or different owner, even when the grant names the user" do
          {"D:P(A;OICI;FA;;;SY)", "O:LSD:P(A;OICI;FA;;;SY)"}.each do |access|
            WindowsUploadDirectory.check_descriptor_for_spec(access).should be_false, access
          end
        end

        it "refuses a missing, empty, unprotected, shared or unusable access list" do
          {
            "O:SY", "O:SYD:P", "O:SYD:(A;OICI;FA;;;SY)",
            "O:SYD:P(A;OICI;FA;;;LS)", "O:SYD:P(A;OICI;FA;;;SY)(A;;FR;;;LS)",
            "O:SYD:P(D;OICI;FA;;;SY)", "O:SYD:P(A;OICI;FR;;;SY)",
            "O:SYD:P(A;OICIIO;FA;;;SY)", "O:SYD:P(A;;FA;;;SY)",
          }.each do |access|
            WindowsUploadDirectory.check_descriptor_for_spec(access).should be_false, access
          end
        end

        it "refuses an ordinary file and a directory reparse point with the same private descriptor" do
          {0x80_u32, 0x410_u32}.each do |attributes|
            WindowsUploadDirectory.check_descriptor_for_spec("O:SYD:P(A;OICI;FA;;;SY)", attributes).should be_false
          end
        end
      end
    {% end %}
  end
end
