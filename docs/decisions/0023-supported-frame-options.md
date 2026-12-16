# 0023. Amber accepts DENY and SAMEORIGIN as framing policies

Date 2026-12-13. Pull request #1891. Issue #1772.

Numbered 0014 until it was renumbered for #2020, since other records shared that number. Its old file name was `0014-supported-frame-options.md`.

## What was chosen

The `frame_options` setting accepts the two standalone policies in the [issue table](https://github.com/amberframework/amber/issues/1772), ignoring ASCII letter case. An empty value disables this header. Applications that permit a specific origin can use the `frame-ancestors` directive of their content security policy.

## Why

[RFC 7034 section 2.1](https://www.rfc-editor.org/rfc/rfc7034.html#section-2.1) also defines an origin-bearing ALLOW-FROM form. The issue sets SAMEORIGIN as the largest supported value. Limiting Amber to standalone policies keeps origin lists in one setting and reports configuration mistakes at startup.

## Evidence

The assignment and YAML examples in `spec/amber/configuration/security_headers_config_spec.cr` accepted ALLOWALL on the parent. The changed setting reports a configuration error on each path. The setter checks the policy before replacing the previous value.

## Rejected

- Treating every printable string as a valid policy left operators unable to spot a typo during startup.
- Accepting ALLOW-FROM would require an additional origin parser and a separate compatibility policy.

## What would change it

Revisit the list when a supported application requires an origin-specific X-Frame-Options policy and can demonstrate that its target browsers enforce it.
