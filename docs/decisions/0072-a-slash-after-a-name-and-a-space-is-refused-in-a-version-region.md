# 0072. A slash after a name and a space, with no space after it, is refused in a version region

Date: 2026-12-17. Pull request: #2271. Issue: #2269.

## What was chosen
On a code line below Crystal 1.22, `scripts/check_floor_build_reach.rb` refuses a `/` that follows a name and a space and has no space after it (`x = foo /ab`, `size /2`, `x = foo /ab/`), with ``line N: after a name and a space, a `/` with no space after it starts a regex when the name is a call; write a division with a space after the `/` (`size / 2`) and a regex argument in parentheses (`foo(/ab/)`); got <line>``. A `/` followed by a space, or by `=` and a space (`size /= 2`), divides; a `/` after a number, a `)`, a `]` or an instance variable divides; a `/` after an operator, an opening bracket or a keyword starts a regex, as before. A `/` or a backtick inside a string interpolation (`"#{foo /ab}"`, ``"#{`ls}"``) is refused with the interpolation message, since the scanners do not read the code inside `#{...}`. A backtick command is read like a string: closed on its line it is accepted, and left open at the end of the line it is refused like a string that runs past its line.

## Why
The line scanners read each line alone. A regex left open at the end of a line carries its text onto the next lines unread, where a `def x` or a `{{` would be read as code (#2238). After a name and a space, the compiler reads `/` as a regex start when the name is a method call with no parentheses and as a division when the name is a local variable; the text of one line cannot tell which. Refusing the line names the problem; guessing either way could hide code.

## Evidence
`scripts/check_floor_build_reach_test.rb`, `test_a_slash_after_a_name_and_a_space_with_no_space_after_it_is_refused`: ten refused lines and twelve accepted ones; the same test reads `DOC = foo /ab` and ``DOC = `ab`` before a `def x` line in the layout of the probes from the review of #2238 and refuses line 5. No line in `src/` today has either form: the reach run on Crystal 1.20.0 reports no refusal.

## Rejected
- Reading `size /2` as a division, as #2269 suggested if possible: the compiler reads it as a regex start when `size` is a method call, which is the common case in Amber's code.
- Reading every such `/` as a regex start: a division written `count /2` would blank the rest of the line.

## What would change it
- The line scanners replaced by the compiler's own lexer or parser, which knows which names are local variables.

## Cost
- A contributor writes `size / 2` or `foo(/ab/)` in a region below 1.22; the refusal message gives both forms.
