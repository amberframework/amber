# node-fastify: Node.js LTS with Fastify (Round 28 AC6 peer)

Node.js 26.14.0 (the current LTS line, "Lithium", on 2026-12-04) and Fastify 5.12.8 (its current
release). It serves the AC6 workload from
[`benchmarks/schema_contract_http_server.cr`](../../../../schema_contract_http_server.cr):
1,000 filler routes `GET /bench/filler/N/:id`, plus `POST /bench/json-decode-only` and
`POST /bench/validated`.

| File | What it is |
|---|---|
| `server.js` | the Fastify app: routes, the RequestContract JSON schema, the response schema, the TLS options |
| `package.json`, `package-lock.json` | Fastify pinned exactly; the lockfile (v3) carries a sha512 `integrity` for each of its 48 packages |
| `build.sh OUT_DIR` | checks the pinned `SHASUMS256.txt`, then the Node tarball against its pin and its line in that file (fails closed), installs Node under `/opt/r28/node-fastify/toolchain`, refuses a lock entry without sha512 integrity, runs `npm ci --omit=dev --ignore-scripts` from an empty cache, and packs the app, `node_modules` and the `node` binary into `node-fastify.tar.gz`, plus `build.json` |
| `run.sh` | `exec`s `runtime/bin/node server.js` with `NODE_ENV=production`; reads `PORT`, `MODE` (`tls` or `plain`), `TLS_CERT`, `TLS_KEY`, `BIND` |
| `framework.json` | versions, pins, guides, process model (INTERFACE.md) |

## The workload

- P0: `GET /bench/filler/0/1` replies 200, `Content-Type: text/plain`, body `unused`.
- P1: `POST /bench/validated` is validated by Fastify's own JSON-schema validation (Ajv, compiled
  once at boot): `additionalProperties: false`, every field required, `request_id` 20..40
  characters, `account_id` `format: uuid`, `email` `format: email`, `quantity` an integer
  1..100, `priority` an integer in `[1, 2, 3]`, `tags` an array of strings, `note` at most 200
  characters. A failed validation gets 422 with an empty body (`attachValidation`, then
  `reply.code(422)`); a body Fastify cannot parse also gets 422 (the error handler maps
  Fastify's 400 to 422). Valid input gets 200 with `Content-Type: application/json` and the
  reply serialized by the route's response schema (fast-json-stringify) in Amber's field order.

Two settings make the bytes match Amber's:
- Fastify's default Ajv options include `removeAdditional: true`, which silently drops unknown
  properties instead of refusing them. RequestContract refuses them, so `removeAdditional` is
  turned off.
- Fastify appends `; charset=utf-8` to a JSON content type when the reply is an object or a
  string. The reply is serialized with `reply.serialize` and sent as a `Buffer`, which Fastify
  sends with the exact `Content-Type: application/json` Amber sends. Node encodes a string into
  bytes before writing it anyway, so this adds no work.

Format differences, recorded rather than worked around: Ajv's `uuid` format accepts the
hyphenated and `urn:uuid:` forms but not 32 bare hex digits (Crystal's `UUID.new` accepts all
three), and Ajv's `email` format is stricter than Amber's loose email shape. Neither difference
touches the measured request, which is valid under both.

## Production guides and what was applied

| Guide | Applied | Not applied, and why |
|---|---|---|
| [Fastify: Recommendations](https://fastify.dev/docs/latest/Guides/Recommendations/) | one process on the target's one vCPU (the guide: "It is totally fine to run Node.js applications with 1 vCPU" for throughput); response schemas for serialization; Ajv `allErrors` left off | "Use a reverse proxy" is what the Caddy row measures; the T1 row measures Fastify's own TLS, as INTERFACE.md asks |
| [Fastify: Validation and Serialization](https://fastify.dev/docs/latest/Reference/Validation-and-Serialization/) | body schema with formats `uuid` and `email`, `removeAdditional: false`, response schema | |
| [Node.js, the difference between development and production](https://nodejs.org/en/learn/getting-started/nodejs-the-difference-between-development-and-production) | `NODE_ENV=production` | |
| [npm ci](https://docs.npmjs.com/cli/v11/commands/npm-ci) | `npm ci --omit=dev --ignore-scripts` from the committed lockfile | |
| [Node.js `tls`](https://nodejs.org/api/tls.html) | `minVersion` and `maxVersion` `TLSv1.3`; ciphers `TLS_AES_128_GCM_SHA256:TLS_CHACHA20_POLY1305_SHA256:TLS_AES_256_GCM_SHA384` with `honorCipherOrder`; `ecdhCurve` `X25519:P-256`; ALPN `http/1.1` | session tickets stay at Node's (OpenSSL's) default |

Other settings: Fastify's logger is off (`logger: false`), so there is no request log;
`noDelay: true` (Node's default, stated) sets TCP_NODELAY; keep-alive is on, with
`keepAliveTimeout` raised from Fastify's 72 s to 10 minutes because the idle-memory cells hold
keep-alive connections open for minutes and Amber closes none of them.

## Build and run

```
./build.sh /tmp/out                      # on the load generator, as root
mkdir app && tar -xzf /tmp/out/node-fastify.tar.gz -C app
PORT=8443 MODE=tls TLS_CERT=cert.pem TLS_KEY=key.pem app/run.sh
PORT=8080 MODE=plain app/run.sh          # 127.0.0.1, behind Caddy
ruby ../smoke.rb --host 127.0.0.1 --port 8443 --name node-fastify
```

To change Fastify's version: edit `package.json`, run `npm install --package-lock-only
--ignore-scripts` with the pinned Node, and commit both files.
