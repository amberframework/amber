require "json"
require "./changed_file"

module Contributing
  module Github
    # What one commit changes against a branch, as `GET /compare/BASE...HEAD`
    # answers. It is read by commit, so a push during a run cannot swap the
    # list. `files` has no default: an answer without it raises, which leaves
    # the statuses pending rather than passed.
    struct CommitComparison
      include JSON::Serializable

      # GitHub lists at most this many files, and does not say when it cut
      # the list.
      MAXIMUM_LISTED_FILES = 300

      @[JSON::Field(key: "files")]
      getter list_of_changed_files : Array(ChangedFile)

      def initialize(@list_of_changed_files : Array(ChangedFile))
      end

      # Returns true when the list is short enough to be known complete.
      def lists_every_file? : Bool
        list_of_changed_files.size < MAXIMUM_LISTED_FILES
      end

      # Returns every path the commit changes, a renamed file's old path
      # included, each once.
      def list_of_paths : Array(String)
        list_of_changed_files.flat_map(&.list_of_paths).uniq
      end
    end
  end
end
