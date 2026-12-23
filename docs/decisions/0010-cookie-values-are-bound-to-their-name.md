# 0010. Signed and encrypted cookie values carry their cookie name, and values in the old form are refused at once

Date: 2026-12-10. Pull request: #1858. Issue: none (session handling stability work).

## What was chosen
`SignedStore` signs `amber.purpose:<name bytesize>:<name>:<base64 value>` instead of the bare value, and `EncryptedStore` authenticates `AMB2purpose:<name bytesize>:<name>` with each XChaCha20-Poly1305 message instead of the bare `AMB2` header. A value read under any other cookie name fails verification. Values in the old form (written by 2.0.0-beta.21 and earlier, with no name) are refused from the upgrade on: the stores read them as missing, so an old session cookie is no session, its user signs in again, and it adds nothing to the revoked session list.

## Why
Before this, any value an app signed or encrypted under one cookie name verified under every other name with the same secret. An app that signs text a visitor chooses (`cookies.signed["pref"] = params["pref"]`) handed that visitor a valid session cookie of their choosing. Putting the name inside what is signed closes that without a new key or format version. Base64 has no `:`, and the name carries its length, so a bound input never equals an old-form input or another name's input. Amber 2.0 betas keep no backward compatibility between betas, so the old form is refused at once: one sign-in per user at the upgrade, and no code path that reads a value whose name cannot be checked.

## Evidence
- `spec/amber/router/session/session_lifetime_and_sign_out_spec.cr`, "refuses a value signed under another cookie name as the session": on the parent commit a value signed under `pref` reads as the session; here it is refused.
- `spec/amber/router/cookies/cookie_name_binding_spec.cr`: name binding for both stores, and a value with no name read as missing by both.
- `spec/amber/router/session/revocation_capacity_and_issue_time_spec.cr`, "a session cookie in the form written by 2.0.0-beta.21": every shape of old session cookie is no session in both session stores, while the same session in the current form is read, and an old cookie's sign-out lists nothing.

## Rejected
- A new format version (a new header for encrypted values, a new separator for signed ones): the name fits inside the existing formats, and a version marker adds nothing a reader needs.
- Reading the old form until a fixed date and rewriting it in the new form: it keeps users signed in through the upgrade, but every reader of a value would need a second path whose name cannot be checked, and betas carry no compatibility promise.
- A setting for how long the old form is read: one more setting for a step every app passes through once.

## What would change it
A stable 2.x release that must read cookies from an earlier stable release would read the old form for a bounded window, rewriting it in the new form.
