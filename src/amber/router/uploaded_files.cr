module Amber::Router
  # Keeps every file part in arrival order (RFC 7578 section 4.3).
  # Ordinary indexing returns the last file for a name.
  class UploadedFiles
    @latest_by_field = {} of String => File
    @parts_by_field = {} of String => Array(File)
    @list_of_parts = [] of Tuple(String, File)
    @owned_by_path = {} of String => File

    delegate :[], :[]?, :fetch, :has_key?, :keys, :values, :each, :each_key, :each_value, :size, :empty?, to: @latest_by_field

    # Adds one file to the request and updates the single-file view.
    def add_part(field : String, upload : File) : Nil
      @owned_by_path[upload.path] = upload
      @list_of_parts << {field, upload}
      (@parts_by_field[field] ||= [] of File) << upload
      @latest_by_field[field] = upload
    end

    # Replaces the whole field with one file at the end of the part list.
    def []=(field : String, upload : File) : File
      delete(field)
      add_part(field, upload)
      upload
    end

    # Removes a field from both views. Its tempfiles still belong to the request.
    def delete(field : String) : File?
      return unless previous = @latest_by_field.delete(field)
      @parts_by_field.delete(field)
      @list_of_parts.reject! { |part| part[0] == field }
      previous
    end

    # Returns a copy so a caller cannot mutate the request through the list.
    def get_all(field : String) : Array(File)
      if parts = @parts_by_field[field]?
        return parts.dup
      end
      [] of File
    end

    # Visits every visible file part in arrival order.
    def each_part(& : String, File ->) : Nil
      @list_of_parts.each { |key, upload| yield key, upload }
    end

    # Clears the visible fields while retaining ownership until teardown.
    def clear : self
      @list_of_parts.clear
      @parts_by_field.clear
      @latest_by_field.clear
      self
    end

    # Releases each request tempfile once, including replaced and removed parts.
    def release_files(& : File ->) : Nil
      @owned_by_path.each_value { |upload| yield upload }
      @owned_by_path.clear
      clear
    end
  end
end
