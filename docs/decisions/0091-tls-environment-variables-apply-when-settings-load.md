# 0091. TLS environment variables apply when settings load

Date: 2027-01-01. Issue: #2515.

## What was chosen

Apply the same five `AMBER_SERVER_SSL_*` variables to the HTTPS listener
whether settings come from a nested file, a flat file or the development
and test defaults. Each variable takes priority over its own field.
The flat format keeps its two existing path fields.

## Why

An operator can supply the key in one place and the certificate in another.
Both paths must reach the listener and its startup checks. A flat file also
lets an initializer change other properties before the application first
asks for a typed section. Load the TLS settings at startup and carry them
into that first conversion, including any edits to the paths.

## Evidence

- `spec/amber/environment/tls_overrides_spec.cr` varies file and environment
  presence independently for every TLS setting. It changes the ticket
  variable and the application’s database URL after loading. The first
  conversion sees the original ticket count and the new database URL.
- `spec/amber/ssl/tls_files_together_spec.cr` starts an application with
  a generated certificate and checks the scheme returned over HTTPS.

## Rejected

- Applying every server variable to flat files would change the port of
  applications that already set `AMBER_SERVER_PORT` for a nested file.
- Reading `settings.server` while loading a flat file would copy other
  sections too early. Waiting until the first read of `settings.server`
  to read the variables would let later environment changes alter TLS.

## What would change it

Revisit this if Amber retires flat files or explicitly changes when
applications may configure flat properties during startup.
