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

## macOS and Linux

The steps, settings and messages are the same on both. These are the differences:

| | macOS | Linux |
|---|---|---|
| Tools for this page | `openssl` and `curl` come with macOS | On Ubuntu: `sudo apt-get install -y openssl curl` |
| Ports below 1024, such as 443 | Work without `sudo` when `server.host` is `0.0.0.0`, not `127.0.0.1` | Refused on every address until you [allow the app to use them](#use-port-443) |
| [A build with `-Duse_openssl`](#if-you-build-with-openssl) | Needs Homebrew's `openssl@4` | On Ubuntu: needs `libssl-dev` and `pkg-config`, and one more setting on 24.04 |

**In a container or a virtual machine**, change the `host:` line to `host: "0.0.0.0"` when you edit the
settings file in step 3. `amber new` writes `127.0.0.1` for
development, and then only programs inside that machine reach the app. The certificate must also name the
address you open: the one from step 2 names only `localhost`.

These steps were run on macOS 27 (Apple Silicon) and on Ubuntu 24.04 (ARM64, in a container). They have not been run on an
Intel or AMD machine.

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

**In the settings file.** Unless you set `AMBER_ENV`, the app runs in development and reads
`config/environments/development.yml`. With `AMBER_ENV=production` it reads
`config/environments/production.yml`. Change only the file of the environment you run.
Add these three `ssl` lines directly below the `server:` line that is already there, and keep the lines that
follow it:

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

Build and start the app from its own folder. `ls src/*.cr` shows the app's main file. If it is not
`src/my_app.cr`, use that file's name, without `.cr`, in place of `my_app` in every command on this page. If the app has no `lib/`
folder yet, run `minecart install` first.

```bash
mkdir -p bin
crystal-alpha build src/my_app.cr -o bin/my_app
./bin/my_app
```

On Linux the build may print `pkg-config: not found`. The normal build works without it.

The startup line shows `https://`. If it shows `http://`, the app did not get the paths: go back to step 3.
The line appears just before the app opens its port, so check with a request too, from a second terminal in
the same folder.

The app serves HTTPS on `server.port`, 3000 by default, and speaks TLS 1.3 only:

```bash
curl --cacert config/tls/cert.pem https://localhost:3000/
```

The app may log a warning that a connection `negotiated X25519, not the hybrid post-quantum key exchange`.
It means the client, such as an older `curl`, does not offer the newer key exchange. The connection is still
encrypted with TLS 1.3.

## Use port 443

1. In the settings file from step 3, make these two lines under `server:` read:

   ```yaml
     host: "0.0.0.0"
     port: 443
   ```

2. On Linux only, allow the built app to use the port. Repeat the `setcap` line after every build, before
   you start the app:

   ```bash
   sudo apt-get install -y libcap2-bin
   sudo setcap cap_net_bind_service=+ep bin/my_app
   ```

3. Start the app again. The address no longer needs a port:

   ```bash
   curl --cacert config/tls/cert.pem https://localhost/
   ```

## If you build with OpenSSL

HTTPS in the normal build needs no OpenSSL library. Skip this part unless you build with `-Duse_openssl`, for example
because your mail server offers only TLS 1.2.

1. Install the library: `brew install openssl@4` on macOS, or
   `sudo apt-get install -y libssl-dev pkg-config` on Ubuntu.
2. On Ubuntu 24.04, add the `key_exchange_groups` line to the settings file, inside `ssl`. Its OpenSSL 3.0
   lacks the first group in Amber's default list, so without this line the app stops at start and names
   `server.ssl.key_exchange_groups`:

   ```yaml
   server:
     ssl:
       key_file: config/tls/key.pem
       cert_file: config/tls/cert.pem
       key_exchange_groups: [x25519, secp256r1]
   ```

3. Build with the flag:

   ```bash
   crystal-alpha build src/my_app.cr -o bin/my_app -Duse_openssl
   ```

4. On Linux with port 443, run the `setcap` line again. Then start the app as in step 4 above.

## If the app stops at start

| Message | What to do |
|---|---|
| `server.ssl.cert_file is not set; HTTPS needs both server.ssl.key_file and server.ssl.cert_file. Set both, or leave both out to serve plain HTTP` | Set the certificate path too, or remove the key path. |
| `server.ssl.key_file is not set; HTTPS needs both …` | Set the key path too, or remove the certificate path. |
| `server.ssl.cert_file is empty; HTTPS needs both …` or `server.ssl.key_file is empty; …` | Give it a path. For plain HTTP, unset the variable with `unset AMBER_SERVER_SSL_KEY_FILE AMBER_SERVER_SSL_CERT_FILE`: a variable set to nothing counts as empty. |
| `OpenSSL cannot apply server.ssl.key_exchange_groups: …. Name groups this OpenSSL supports, …` | Set the list as in [If you build with OpenSSL](#if-you-build-with-openssl). |
| `Could not bind to '0.0.0.0:443': Permission denied` | See [Use port 443](#use-port-443). |
| `The HTTPS listener (server.ssl.key_file and server.ssl.cert_file) needs TLS, and this app does not require "amber/tls". …` | Do step 1. |

If the app starts but every HTTPS request fails, run the key check in step 2.

[HTTP/2](http2.md) is on by default with HTTPS. The other TLS settings are in the
[configuration guide](configuration.md#serving-https-from-the-app-require-ambertls).
