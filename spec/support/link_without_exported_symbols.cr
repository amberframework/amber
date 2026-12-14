# Links the Linux spec binary without exporting its Crystal symbols.
#
# Crystal links every Linux program with `-rdynamic`, so a non-release build
# puts each method symbol into the dynamic symbol table. Crystal before 1.23
# writes inherited and generic methods as `*Receiver@Owner#method`, and GNU ld
# reads the text after `@` as a symbol version, adding one version definition
# per name. A version index is 15 bits wide: once the suite passed 32,767 of
# them, indices wrapped onto the libc version that `environ` needs, and the
# binary stopped at startup with "undefined symbol: environ, version <some
# Crystal method>" (crystal-lang/crystal#18055, fixed by
# crystal-lang/crystal#17953 in 1.23.0).
#
# `--no-export-dynamic` overrides the `-export-dynamic` that `-rdynamic`
# adds: the method symbols stay in the static symbol table, where DWARF
# backtraces still find them, and get no version definitions.
#
# The compiler passes a lib's `@[Link]` flags only when the program calls one
# of its functions, so the lib binds `getpid` and the call below uses it.
{% if flag?(:linux) %}
  @[Link(ldflags: "-Wl,--no-export-dynamic")]
  lib LibAmberSpecLinkage
    fun process_id = getpid : LibC::PidT
  end

  LibAmberSpecLinkage.process_id
{% end %}
