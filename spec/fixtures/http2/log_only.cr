require "ecr"

# Trace each expansion in this standalone compiler process. Keep the standard
# embed body so a template that fails to compile also fails the probe.
module ECR
  macro embed(filename, io_name)
    {% puts "amber.ecr.embed" %}
    \{{ run("ecr/process", {{ filename }}, {{ io_name.id.stringify }}) }}
  end
end

require "../../../src/amber"

{% if flag?(:application_symbol) %}
  # The linker may require this symbol only from the final application.
  fun amber_application_only : Nil
  end
{% end %}

{% if flag?(:embed_control) %}
  ECR.render(__FILE__)
{% end %}

Log.info { "amber-log-only" }
