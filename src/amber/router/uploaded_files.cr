module Amber::Router
  # Keeps every file part in arrival order (RFC 7578 section 4.3).
  # Ordinary hash indexing continues to return the last file for a name.
  class UploadedFiles
    # Keep Hash itself concrete. The configuration field inspector reflects
    # on a hash's key and value type arguments.
    @latest_by_field = {} of String => File
    forward_missing_to @latest_by_field

    @list_of_parts = [] of Tuple(String, File)

    # Adds one file to the request and updates the single-file view.
    def add_part(field : String, upload : File) : Nil
      @list_of_parts << {field, upload}
      @latest_by_field[field] = upload
    end

    # Returns every file received under *field* in arrival order.
    def get_all(field : String) : Array(File)
      matches = [] of File
      each_part { |key, upload| matches << upload if key == field }
      matches
    end

    # Visits each received file exactly once, including repeated names.
    def each_part(& : String, File ->) : Nil
      if @list_of_parts.empty?
        @latest_by_field.each { |key, upload| yield key, upload }
      else
        @list_of_parts.each { |key, upload| yield key, upload }
      end
    end

    # Releases both views when the request has finished.
    def clear : self
      @list_of_parts.clear
      @latest_by_field.clear
      self
    end
  end
end
