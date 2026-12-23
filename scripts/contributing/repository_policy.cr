require "./check_error"
require "./claim_rules"

module Contributing
  # Settings shared by the recorder, trusted writer and claim handlers.
  # An explicit "none" means only the two mandatory issue checks.
  struct RepositoryPolicy
    LIST_OF_GATES = {"description", "author-gate", "approval"}

    getter branch : String
    getter claim_label : String
    getter? description : Bool
    getter? author_gate : Bool
    getter? approval : Bool

    # Accepts the unambiguous subset of branch and label names used by callers.
    # See docs/decisions/0022-share-the-contributor-process.md for the
    # separation of code and policy.
    def initialize(@branch : String = "v2-dev", @claim_label : String = ClaimRules::LABEL_NAME, review_gates : String = "all")
      unless valid_branch?
        raise CheckError.new("Expected a branch of 1 to 255 ASCII characters with valid path components.")
      end
      unless @claim_label.matches?(/\A[A-Za-z0-9][A-Za-z0-9 ._:-]{0,49}\z/) && @claim_label == @claim_label.strip
        raise CheckError.new("Expected a claim label of 1 to 50 characters starting with a letter or digit.")
      end
      list_of_gates = review_gates.split(',')
      unless review_gates == "all" || review_gates == "none" ||
             (!list_of_gates.empty? && list_of_gates.uniq == list_of_gates && list_of_gates.all? { |gate| LIST_OF_GATES.includes?(gate) })
        raise CheckError.new("Expected all, none or a unique list of description,author-gate,approval.")
      end
      @description = review_gates == "all" || list_of_gates.includes?("description")
      @author_gate = review_gates == "all" || list_of_gates.includes?("author-gate")
      @approval = review_gates == "all" || list_of_gates.includes?("approval")
    end

    # Reads a caller's own file, failing visibly when an enabled gate needs it.
    def read(directory : String, relative_path : String, required : Bool) : String
      path = File.join(directory, relative_path)
      return File.read(path) if File.file?(path) && !File.symlink?(path)
      raise CheckError.new("Missing contributor policy file: #{relative_path}") if required
      ""
    end

    private def valid_branch? : Bool
      return false unless @branch.matches?(/\A[A-Za-z0-9_][A-Za-z0-9_.\/-]{0,254}\z/)
      return false if @branch.includes?("..") || @branch.ends_with?('.') || @branch == "HEAD"
      @branch.split('/').all? do |part|
        !part.empty? && !part.starts_with?('.') && !part.ends_with?(".lock")
      end
    end
  end
end
