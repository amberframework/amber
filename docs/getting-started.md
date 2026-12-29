# Getting Started

This guide creates the supported Amber V2 beta application: a server-rendered
web app using ECR templates and the standalone Amber CLI.

## Prerequisites

- A platform and installation method listed in the beta support guide
- Crystal 1.22 or newer (but earlier than Crystal 2.0)
- Git and Minecart
- Amber CLI 2.0.22 or newer

Follow the [beta installation guide](beta-installation.md) if `amber --version`
does not work yet.

## Create the application

```bash
amber new my_app --type web
cd my_app
minecart install
```

`--type web` is explicit so the command remains reproducible as more app types
are added. The generated application uses:

- Amber from `amberframework/amber`, pinned by a `commit:` line whose comment
  names the release (Amber CLI 2.0.24 and 2.0.25 pin `v2.0.0-beta.21`).
- ECR templates
- typed, sectioned environment configuration
- a manifest-backed static-asset pipeline for CSS, JavaScript, images, fonts,
  and other browser files
- Grant models with SQLite as the zero-configuration development database
- Micrate-powered migrations through `amber database`

Choose `--database pg` or `--database mysql` when creating the app if you need
a server database. The generator writes the matching driver, connection, and
environment configuration into the new project.

Update the generated `shard.yml` in one step.
When the pinned Amber release is older than 2.0.0-beta.26.1, replace its `commit:` line with
`version: 2.0.0-beta.26.1`, as shown under "Manual framework installation".
For `grant`, replace the old selector with `version: "0.32.6"`. For
`asset_pipeline`, use `version: "0.45.0"`, the release that follows beta.26.1; update once it is out.
All three require Beryl 0.2.14 and Mica 0.10.6.
[MySQL apps](../RELEASE_NOTES_V2_BETA26_1.md#apps-with-grant-or-asset_pipeline) also need crystal-mysql 0.22.2: replace
the old selector of `mysql` with `version: "0.22.2"`.

Run `minecart update amber grant asset_pipeline`, adding `mysql` if you use it.
Compare `shard.lock` with the published versions and checksums of [Grant](../RELEASE_NOTES_V2_BETA26_1.md#apps-with-grant-or-asset_pipeline)
and [asset_pipeline](../RELEASE_NOTES_V2_BETA26_1.md#apps-with-grant-or-asset_pipeline).
Commit both files once the lock lists
`amber` at `2.0.0-beta.26.1`; run `minecart install --frozen` on later installs.

## Verify before you edit

Run the generated specs and build the application:

```bash
crystal spec
amber assets check
crystal build src/my_app.cr -o bin/my_app
```

Start the development watcher:

```bash
amber watch
```

Open <http://localhost:3000>. View the page source and follow its fingerprinted
`/assets/stylesheets/app-....css` URL to confirm that the manifest, helper, and
static server agree. The stylesheet and JavaScript module tags include
`integrity="sha256-..."`. Stop the watcher with `Ctrl-C`.

## Add a route

The generated app includes `HomeController`. Add this action to
`src/controllers/home_controller.cr`:

```crystal
def health
  respond_with 200 do
    json({status: "ok", amber: Amber::VERSION})
  end
end
```

Then add the route inside the generated `routes :web` block:

```crystal
get "/health", HomeController, :health
```

Restart `amber watch` if needed and visit <http://localhost:3000/health>.

## Add a database-backed resource

Generate the model, migration, controller, schema, views, route, and specs:

```bash
amber generate scaffold Pet name:string:required species:string:required adopted:bool
amber database migrate
crystal spec
```

The model is written to `src/models/pet.cr`, its SQL migration to
`db/migrations/`, and its form partial to `src/views/pet/_form.ecr`. Start the
app and open <http://localhost:3000/pets>.

## Configuration

Generated environment files use V2's typed structure:

```yaml
name: "my_app"

server:
  host: "127.0.0.1"
  port: 3000
  secret_key_base: "" # paste the output of: openssl rand -hex 32

logging:
  severity: "debug"
  colorize: true
```

Environment variables override YAML values:

```bash
AMBER_SERVER_HOST=0.0.0.0 AMBER_SERVER_PORT=8080 amber watch
```

Production needs a secret: the server does not start there without one. Run
`openssl rand -hex 32` once and set the result as `AMBER_SERVER_SECRET_KEY_BASE`,
the same value for every process and host of the app.

See the [configuration guide](guides/configuration.md) for every section and
override.

## Manual framework installation

The CLI is the supported onboarding path. If you need to add Amber to an
existing Crystal application, pin the beta rather than the moving development
branch:

```yaml
dependencies:
  amber:
    github: amberframework/amber
    version: 2.0.0-beta.26.1

crystal: ">= 1.22.0, < 2.0"
```

If your app uses Grant or asset_pipeline, [update those pins with Amber](../RELEASE_NOTES_V2_BETA26_1.md#apps-with-grant-or-asset_pipeline).
For a new lockfile, run `minecart install`. Configure the server as described in the
[routing](guides/routing.md) and [configuration](guides/configuration.md)
guides.

## Generator support during the beta

The web application template, Grant models, SQLite migrations, and resource
scaffolds are release-gated together. Authentication, API-only resource, and
native-app generators remain preview surfaces. See the CLI's generator support
table before relying on a preview surface in a project.

## Next steps

- [Beta installation and troubleshooting](beta-installation.md)
- [Routing](guides/routing.md)
- [Configuration](guides/configuration.md)
- [Schema API](guides/schema-api.md)
- [Background jobs](guides/background-jobs.md)
- [Mailer](guides/mailer.md)
- [Testing](guides/testing.md)
- [Migration from Amber V1](migration-guide.md)
