# HTTPS from your app

This page is complete by itself: follow the steps in order to serve HTTPS from an Amber app.
If a proxy or load balancer handles HTTPS for you, stop here and read
[Running behind a TLS-terminating proxy](configuration.md#running-behind-a-tls-terminating-proxy).

## The rule

HTTPS needs two files: a private key and its certificate. Set both, or neither.

| Key setting | Certificate setting | What the app does |
|---|---|---|
| a path | a path | Serves HTTPS |
| not set | not set | Serves plain HTTP |
| a path | not set or empty | Stops at start and names the certificate setting |
| not set or empty | a path | Stops at start and names the key setting |
| empty | empty or not set | Stops at start and names both settings |

## 1. Require TLS

In `config/application.cr`, add `require "amber/tls"` on the line right after `require "amber"`. An app made
with `amber new my_app --tls` already has it.

```crystal
require "amber"
require "amber/tls"
```

## 2. Get the two files

Both are PEM files. The certificate file starts with your app's own certificate, followed by the rest of
its chain. The key is P-256, Ed25519, or RSA of 2,048 to 4,096 bits.

To try HTTPS on your own machine, make a pair for `localhost`:

```bash
mkdir -p config/tls
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 \
  -keyout config/tls/key.pem -out config/tls/cert.pem \
  -subj /CN=localhost -addext subjectAltName=DNS:localhost
echo "config/tls/" >> .gitignore
```

Check that the key belongs to the certificate. In bash or zsh, this prints nothing when they match:

```bash
diff <(openssl x509 -in config/tls/cert.pem -noout -pubkey) <(openssl pkey -in config/tls/key.pem -pubout)
```

## 3. Set both paths

Use one of these two ways. A relative path starts at the folder you run the app from.

**In the settings file** of the environment you run: `config/environments/development.yml` on your own
machine, `config/environments/production.yml` with `AMBER_ENV=production`. Leave the other files as they are.
Add `ssl` under the `server:` section that is already there:

```yaml
server:
  ssl:
    key_file: config/tls/key.pem
    cert_file: config/tls/cert.pem
```

**With environment variables**, which win over the file:

```bash
export AMBER_SERVER_SSL_KEY_FILE=config/tls/key.pem
export AMBER_SERVER_SSL_CERT_FILE=config/tls/cert.pem
```

The variables need a settings file with a `server:` section, as `amber new` writes it. An app with the
older flat file (`host:` and `port:` at the top level), or with no file in development, ignores them and
serves plain HTTP ([#2515](https://github.com/amberframework/amber/issues/2515)). Move that file to the
`server:` form above, or set `ssl_key_file` and `ssl_cert_file` at its top level.

## 4. Start and check

Start the app. Its startup line shows `https://`. If it shows `http://`, the app did not get the paths:
go back to step 3.

The app serves HTTPS on `server.port`, 3000 by default, and speaks TLS 1.3 only:

```bash
curl --cacert config/tls/cert.pem https://localhost:3000/
```

## If the app stops at start

| Message | What to do |
|---|---|
| `server.ssl.cert_file is not set; HTTPS needs both server.ssl.key_file and server.ssl.cert_file. Set both, or leave both out to serve plain HTTP` | Set the certificate path too, or remove the key path. |
| `server.ssl.key_file is not set; HTTPS needs both …` | Set the key path too, or remove the certificate path. |
| `server.ssl.cert_file is empty; HTTPS needs both …` or `server.ssl.key_file is empty; …` | Give it a path. For plain HTTP, unset the variable with `unset AMBER_SERVER_SSL_KEY_FILE AMBER_SERVER_SSL_CERT_FILE`: a variable set to nothing counts as empty. |
| `The HTTPS listener (server.ssl.key_file and server.ssl.cert_file) needs TLS, and this app does not require "amber/tls". …` | Do step 1. |

If the app starts but every HTTPS request fails, run the key check in step 2.

[HTTP/2](http2.md) is on by default with HTTPS. The other TLS settings are in the
[configuration guide](configuration.md#serving-https-from-the-app-require-ambertls).
