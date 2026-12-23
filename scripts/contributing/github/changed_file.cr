require "json"

module Contributing
  module Github
    # One file a pull request changes, as `GET /pulls/N/files` lists it.
    struct ChangedFile
      include JSON::Serializable

      getter filename : String
      getter previous_filename : String? = nil

      def initialize(@filename : String, @previous_filename : String? = nil)
      end

      # Returns the path at the head and, for a renamed file, its old path.
      def list_of_paths : Array(String)
        if old_path = previous_filename
          [filename, old_path]
        else
          [filename]
        end
      end
    end
  end
end
