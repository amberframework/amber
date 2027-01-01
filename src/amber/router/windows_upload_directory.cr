{% if flag?(:win32) %}
  require "crystal/system/windows"
  require "c/fileapi"
  require "c/handleapi"
  require "c/winbase"
{% end %}

module Amber::Router
  # Creates and verifies the private directory for multipart tempfiles.
  private module WindowsUploadDirectory
    # Accepts only a real directory owned by this user with a single grant
    # to that user. An unknown fact always refuses the candidate.
    def self.accepts?(*, real_directory : Bool, current_owner : Bool, entry_count : UInt16, user_grant : Bool) : Bool
      real_directory && current_owner && entry_count == 1 && user_grant
    end

    {% if flag?(:win32) %}
      @[Link("advapi32")]
      private lib LibSecurity
        struct TokenUser
          sid : LibC::SID*
          attributes : UInt32
        end

        # TOKEN_USER_MAX_SIZE includes space for SECURITY_MAX_SID_SIZE bytes.
        struct UserBuffer
          user : TokenUser
          storage : UInt8[68]
        end

        struct Acl
          revision : UInt8
          reserved : UInt8
          size : UInt16
          entry_count : UInt16
          padding : UInt16
        end

        # The SID follows this fixed prefix of an ACCESS_ALLOWED_ACE.
        struct Grant
          kind : UInt8
          flags : UInt8
          size : UInt16
          mask : UInt32
        end

        fun GetTokenInformation(token : LibC::HANDLE, kind : UInt32, buffer : UserBuffer*, size : UInt32, used : UInt32*) : LibC::BOOL
        fun ConvertStringSecurityDescriptorToSecurityDescriptorW(text : LibC::LPWSTR, revision : UInt32, descriptor : Void**, size : UInt32*) : LibC::BOOL
        fun GetSecurityInfo(handle : LibC::HANDLE, kind : UInt32, fields : UInt32, owner : LibC::SID**, group : LibC::SID**, dacl : Acl**, sacl : Acl**, descriptor : Void**) : UInt32
        fun GetSecurityDescriptorOwner(descriptor : Void*, owner : LibC::SID**, defaulted : LibC::BOOL*) : LibC::BOOL
        fun GetSecurityDescriptorDacl(descriptor : Void*, present : LibC::BOOL*, dacl : Acl**, defaulted : LibC::BOOL*) : LibC::BOOL
        fun GetSecurityDescriptorControl(descriptor : Void*, control : UInt16*, revision : UInt32*) : LibC::BOOL
        fun IsValidSid(sid : Void*) : LibC::BOOL
        fun EqualSid(left : Void*, right : Void*) : LibC::BOOL
        fun IsValidAcl(acl : Acl*) : LibC::BOOL
        fun GetAce(acl : Acl*, index : UInt32, entry : Grant**) : LibC::BOOL
        fun GetLengthSid(sid : LibC::SID*) : UInt32
      end

      # GetCurrentThreadEffectiveToken is an inline Windows SDK function.
      # Its pseudo-handle refers to the impersonated user or the process user.
      private EFFECTIVE_TOKEN = LibC::HANDLE.new(-6.to_u64!)
      private TOKEN_USER      =          1_u32
      private READ_CONTROL    = 0x00020000_u32
      private SE_FILE_OBJECT  =          1_u32
      private OWNER_AND_DACL  = 0x00000005_u32
      private PROTECTED_DACL  =     0x1000_u16
      private ACCESS_ALLOWED  =           0_u8
      private OBJECT_INHERIT  =        0x01_u8
      private INHERIT_ONLY    =        0x08_u8
      private FILE_ADD_FILE   =       0x02_u32

      # Verifies the directory Windows actually opened, including after a
      # concurrent creator won the name. Keeps the SID in its stack buffer.
      def self.prepare?(path : String) : Bool
        return false if LibSecurity.GetTokenInformation(EFFECTIVE_TOKEN, TOKEN_USER, out buffer, sizeof(LibSecurity::UserBuffer), out _) == 0
        user = buffer.user.sid
        return false if user.null? || LibSecurity.IsValidSid(user) == 0
        wide_path = Crystal::System.to_wstr(path)
        handle = open_directory(wide_path)
        if handle == LibC::INVALID_HANDLE_VALUE
          return false unless WinError.value == WinError::ERROR_FILE_NOT_FOUND
          return false unless create?(wide_path, user)
          handle = open_directory(wide_path)
          return false if handle == LibC::INVALID_HANDLE_VALUE
        end
        begin
          private_directory?(handle, user)
        ensure
          LibC.CloseHandle(handle)
        end
      end

      private def self.open_directory(path : LibC::LPWSTR) : LibC::HANDLE
        LibC.CreateFileW(path, READ_CONTROL | LibC::FILE_READ_ATTRIBUTES | FILE_ADD_FILE,
          LibC::FILE_SHARE_READ | LibC::FILE_SHARE_WRITE, nil, LibC::OPEN_EXISTING,
          LibC::FILE_FLAG_BACKUP_SEMANTICS | LibC::FILE_FLAG_OPEN_REPARSE_POINT, nil)
      end

      # Set the owner and protected DACL at creation. The sole allow entry
      # grants the user full control of the directory and its children.
      private def self.create?(path : LibC::LPWSTR, user : LibC::SID*) : Bool
        sid = Crystal::System.sid_to_s(user)
        with_descriptor("O:#{sid}D:P(A;OICI;FA;;;#{sid})") do |descriptor|
          attributes = LibC::SECURITY_ATTRIBUTES.new(nLength: sizeof(LibC::SECURITY_ATTRIBUTES), lpSecurityDescriptor: descriptor)
          LibC.CreateDirectoryW(path, pointerof(attributes)) != 0 || WinError.value == WinError::ERROR_ALREADY_EXISTS
        end
      end

      private def self.with_descriptor(access : String, & : Void* -> Bool) : Bool
        return false if LibSecurity.ConvertStringSecurityDescriptorToSecurityDescriptorW(Crystal::System.to_wstr(access), 1, out descriptor, nil) == 0
        begin
          yield descriptor
        ensure
          LibC.LocalFree(descriptor)
        end
      end

      private def self.private_directory?(handle : LibC::HANDLE, user : LibC::SID*) : Bool
        return false if LibC.GetFileInformationByHandle(handle, out info) == 0
        return false unless LibSecurity.GetSecurityInfo(handle, SE_FILE_OBJECT, OWNER_AND_DACL, nil, nil, nil, nil, out descriptor) == 0
        begin
          private_access?(info.dwFileAttributes, descriptor, user)
        ensure
          LibC.LocalFree(descriptor)
        end
      end

      # Require a protected access list so parent permissions cannot flow in.
      private def self.private_access?(attributes : UInt32, descriptor : Void*, user : LibC::SID*) : Bool
        return false if descriptor.null?
        return false if LibSecurity.GetSecurityDescriptorOwner(descriptor, out owner, out _) == 0 || owner.null?
        return false if LibSecurity.GetSecurityDescriptorControl(descriptor, out control, out _) == 0
        return false unless control.bits_set?(PROTECTED_DACL)
        return false if LibSecurity.GetSecurityDescriptorDacl(descriptor, out present, out acl, out _) == 0
        return false if present == 0 || acl.null? || LibSecurity.IsValidAcl(acl) == 0
        kind = attributes & (LibC::FILE_ATTRIBUTE_DIRECTORY | LibC::FILE_ATTRIBUTE_REPARSE_POINT)
        accepts?(real_directory: kind == LibC::FILE_ATTRIBUTE_DIRECTORY, current_owner: LibSecurity.EqualSid(owner, user) != 0,
          entry_count: acl.value.entry_count, user_grant: user_grant?(acl, user))
      end

      private def self.user_grant?(acl : LibSecurity::Acl*, user : LibC::SID*) : Bool
        return false if LibSecurity.GetAce(acl, 0, out grant) == 0
        entry = grant.value
        return false unless entry.kind == ACCESS_ALLOWED && (entry.flags & (OBJECT_INHERIT | INHERIT_ONLY)) == OBJECT_INHERIT
        return false unless entry.mask.bits_set?(FILE_ADD_FILE)
        return false unless entry.size == sizeof(LibSecurity::Grant) + LibSecurity.GetLengthSid(user)
        sid = grant + 1
        LibSecurity.IsValidSid(sid) != 0 && LibSecurity.EqualSid(sid, user) != 0
      end
    {% end %}
  end
end
