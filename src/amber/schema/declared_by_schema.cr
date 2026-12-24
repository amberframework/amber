module Amber::Schema
  # :nodoc:
  #
  # Everything one schema class declares. A subclass starts with a copy of
  # its parent's, so what it declares changes its own only.
  #
  # It stands outside `Definition`, and its name says what it is for: a schema
  # body looks a constant up in `Definition` before it finds the application's.
  class DeclaredBySchema
    getter fields : Hash(String, Definition::FieldDef) = {} of String => Definition::FieldDef
    getter required_fields : Array(String) = [] of String
    getter validators : Array(Validator::Base) = [] of Validator::Base
    getter conditional_groups : Array(Definition::ConditionalGroup) = [] of Definition::ConditionalGroup
    getter source_blocks : Array(Definition::SourceBlock) = [] of Definition::SourceBlock
    property success_type : String? = nil
    property failure_type : String? = nil
    getter content_types : Array(String) = [] of String
    property? additional_properties : Bool = true
    getter nested_schemas : Hash(String, Definition.class) = {} of String => Definition.class
    getter nested_array_schemas : Hash(String, Definition.class) = {} of String => Definition.class
    getter requires_together_groups : Array(Array(String)) = [] of Array(String)
    getter requires_one_of_groups : Array(Array(String)) = [] of Array(String)

    # The fields that still are as the parent declared them.
    getter names_of_inherited_fields : Set(String) = Set(String).new

    # Whether `#start_from` has run.
    getter? started : Bool = false

    # Takes over a copy of what *parent* declares. The two share the
    # validators, which hold no state, and nothing that a declaration changes.
    def start_from(parent : DeclaredBySchema) : Nil
      @started = true
      @fields = parent.fields.transform_values(&.copy)
      @names_of_inherited_fields = parent.fields.keys.to_set
      @required_fields = parent.required_fields.dup
      @validators = parent.validators.dup
      @conditional_groups = parent.conditional_groups.map do |group|
        group.fields = copies_of(group.fields, parent)
        group.required_fields = group.required_fields.dup
        group
      end
      @source_blocks = parent.source_blocks.map do |block|
        block.fields = copies_of(block.fields, parent)
        block
      end
      @success_type = parent.success_type
      @failure_type = parent.failure_type
      @content_types = parent.content_types.dup
      @additional_properties = parent.additional_properties?
      @nested_schemas = parent.nested_schemas.dup
      @nested_array_schemas = parent.nested_array_schemas.dup
      @requires_together_groups = parent.requires_together_groups.map(&.dup)
      @requires_one_of_groups = parent.requires_one_of_groups.map(&.dup)
    end

    # Makes room for the subclass's own declaration of *name*: everything the
    # parent's declaration of that field left behind goes. Does nothing for a
    # field that this class declared itself.
    def replace_inherited_field(name : String) : Nil
      return unless names_of_inherited_fields.delete(name)

      required_fields.delete(name)
      nested_schemas.delete(name)
      nested_array_schemas.delete(name)
      validators.reject! { |validator| validator.is_a?(Validator::NestedField) && validator.field_name == name }
      conditional_groups.each do |group|
        group.fields.reject! { |field| field.name == name }
        group.required_fields.delete(name)
      end
      conditional_groups.reject!(&.fields.empty?)
      source_blocks.each(&.fields.reject! { |field| field.name == name })
      source_blocks.reject!(&.fields.empty?)
    end

    # A group's field shares its options with the entry in `#fields`, so a
    # later `validates_length` reaches both. The copies share theirs too.
    private def copies_of(list_of_fields : Array(Definition::FieldDef), parent : DeclaredBySchema) : Array(Definition::FieldDef)
      list_of_fields.map do |field|
        copied_field = field.copy
        if parent.fields[field.name]?.try(&.options.same?(field.options))
          copied_field.options = fields[field.name].options
        end
        copied_field
      end
    end
  end
end
