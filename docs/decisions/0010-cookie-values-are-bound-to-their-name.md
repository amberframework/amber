# 0010. Signed and encrypted cookie values carry their cookie name, and values in the old form are read until 2027-03-01

Date: 2026-12-10. Pull request: #1858. Issue: none (session handling stability work).

## What was chosen
`SignedStore` signs `amber.purpose:<name bytesize>:<name>:<base64 value>` instead of the bare value, and `EncryptedStore` authenticates `AMB2purpose:<name bytesize>:<name>` with each XChaCha20-Poly1305 message instead of the bare `AMB2` header. A value read under any other cookie name fails verification. Values in the old form (written by 2.0.0-beta.21 and earlier, with no name) are still read until `Amber::Router::Cookies::UnboundValueWindow::ACCEPTED_UNTIL`, 2027-03-01 00:00 UTC; the session stores write such a session back in the new form on the response that read it. From that moment the old form is refused.

An old-form session must look like one beta.21 wrote: a cookie session holds an `id` and no `_issued_at`, and an adapter cookie holds a session id with no `<issue time>|` before it. Anything else in the old form is refused, so a value the app signed for another purpose cannot bring its own issue time. Cookie sessions written by 2.0.0-beta.20 and earlier may hold no `id`; those visitors sign in again once. A cookie session read in the old form keeps its id in `_old_form_id`. beta.21 marked no session as signed in, so `destroy` lists nothing for an old-form session that has not signed in since (anonymous ones included, which keeps the revoked list out of an attacker's reach), and a copy of that old cookie is read as before the upgrade, until `ACCEPTED_UNTIL`. Once the visitor signs in again (`regenerate_session!`), `destroy` keeps the old id revoked until `ACCEPTED_UNTIL` (or the session's own end, if later), so a signed-out copy of the old cookie, which is given a new issue time on every read, is never read again.

## Why
Before this, any value an app signed or encrypted under one cookie name verified under every other name with the same secret. An app that signs text a visitor chooses (`cookies.signed["pref"] = params["pref"]`) handed that visitor a valid session cookie of their choosing. Putting the name inside what is signed closes that without a new key or format version. Base64 has no `:`, and the name carries its length, so a bound input never equals an old-form input or another name's input. Reading the old form for a while keeps every signed-in visitor signed in through the upgrade; refusing it from a fixed date bounds how long a value moved between names in the old form can still be used. 2027-03-01 is about eleven weeks after this change: more than five lifetimes of the two-week sessions `amber new` writes, so any visitor who returns in that time is rewritten in the new form.

## Evidence
- `spec/amber/router/session/session_lifetime_and_sign_out_spec.cr`, "refuses a value signed under another cookie name as the session": on the parent commit a value signed under `pref` reads as the session; here it is refused.
- `spec/amber/router/cookies/cookie_name_binding_spec.cr`: name binding for both stores, the old form read while the window is open and refused once it is closed, and the window's edge one second before and at `ACCEPTED_UNTIL`.

## Rejected
- A new format version (a new header for encrypted values, a new separator for signed ones): the name fits inside the existing formats, and a version marker adds nothing a reader needs.
- Reading the old form with no end: a value moved between names in the old form would then be accepted forever.
- Refusing the old form at once: every visitor would be signed out at the upgrade.
- A setting for the end date: one more setting for a step every app passes through once; an app that upgrades after the date signs its visitors out once, which is the safe outcome.

## Known edge
While the window is open, a value an app signs itself with `MessageVerifier#generate` under `secret_key_base`, with no purpose, reads as an old-form cookie under any name. No Amber code signs a value without a purpose any more. Such a value becomes a session only if it is JSON holding an `id` and no `_issued_at`, and it stops being read at `ACCEPTED_UNTIL`.

## What would change it
Apps that cannot upgrade before 2027-03-01 and cannot afford a single sign-out of their visitors would argue for a later date in a patch release; an app found signing visitor text into cookies would argue for an earlier one.
