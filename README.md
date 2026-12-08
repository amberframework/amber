<p align="center">
<a href="#start">
<picture>
  <source media="(max-width: 600px) and (prefers-color-scheme: dark)" srcset="docs/brand/hero-phone-dark.svg">
  <source media="(max-width: 600px)" srcset="docs/brand/hero-phone-light.svg">
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/hero-dark.svg">
  <img src="docs/brand/hero-light.svg" width="100%" alt="Amber, the Crystal web framework. Build the business. Not the boilerplate. Amber, the framework's lead, sits at a desk and holds out a hand. A terminal types amber generate scaffold Pet and shows what it writes: model, migration, controller, schema, views and specs.">
</picture>
</a>
</p>

<p align="center">
  <picture>
    <source media="(max-width: 600px) and (prefers-color-scheme: dark)" srcset="docs/brand/badges-phone-dark.svg">
    <source media="(max-width: 600px)" srcset="docs/brand/badges-phone-light.svg">
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/badges-dark.svg">
    <img src="docs/brand/badges-light.svg" alt="2.0 beta, Crystal 1.20 or newer, macOS and Linux, SQLite, Postgres and MySQL, MIT license">
  </picture>
</p>

<p align="center">
  <b>Amber is a web framework for <a href="https://crystal-lang.org">Crystal</a>.</b><br>
  One command writes a working feature. The compiler checks it before your users do.
</p>

## Start

```bash
brew install amberframework/amber_cli/amber_cli
amber new pet_tracker --type web
cd pet_tracker
amber generate scaffold Pet name:string:required species:string:required adopted:bool
amber database migrate
amber watch
```

Open <http://localhost:3000> for your first page, and `/pets` for the feature you just made.

> [!IMPORTANT]
> **Amber 2.0.0-beta.19 is a beta.** Use it to try Amber and for new projects that can take breaking changes. Wait for the final release before you run production on it.
> A new app can start one beta behind: [get the newest one](docs/getting-started.md#create-the-application).

[Installation guide](docs/beta-installation.md) · [First app, step by step](docs/getting-started.md) · [Coming from Amber 1.x](docs/migration-guide.md)

<img src="docs/brand/first-page.svg" width="100%" alt="The first page of a new Amber app in a browser. It says: Your new idea starts here. A card lists the first edits to make.">

<p align="center"><i>The first page of a new app, straight from <code>amber new</code>.</i></p>

## What it feels like

Say what a request must look like:

```crystal
class CreatePetSchema < Amber::Schema::Definition
  field :name, String, required: true, max_length: 80
  field :species, String, required: true, enum: ["cat", "dog", "other"]
end
```

Bind it to an action:

```crystal
class PetsController < ApplicationController
  schema :create, CreatePetSchema

  def create
    input = validated_as(CreatePetSchema) # already checked, already typed
    # ...
  end
end
```

A bad request never reaches your code:

<p align="center">
<picture>
  <source media="(max-width: 600px) and (prefers-color-scheme: dark)" srcset="docs/brand/request-phone-dark.svg">
  <source media="(max-width: 600px)" srcset="docs/brand/request-phone-light.svg">
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/request-dark.svg">
  <img src="docs/brand/request-light.svg" width="100%" alt="A request meets the schema. If it fits, your action runs with checked, typed values. If it does not fit, Amber answers 422 with the reasons.">
</picture>
</p>

## What's inside

| What you get | Guide |
|---|---|
| <img src="docs/brand/icon-routes.svg" width="22" height="22" align="top" alt="">&nbsp; Routes, controllers and ECR views | [Routing](docs/guides/routing.md) |
| <img src="docs/brand/icon-schemas.svg" width="22" height="22" align="top" alt="">&nbsp; Requests checked before your code runs | [Schemas](docs/guides/schema-api.md) |
| <img src="docs/brand/icon-jobs.svg" width="22" height="22" align="top" alt="">&nbsp; Background jobs with retries | [Jobs](docs/guides/background-jobs.md) |
| <img src="docs/brand/icon-mail.svg" width="22" height="22" align="top" alt="">&nbsp; Email over SMTP | [Mailer](docs/guides/mailer.md) |
| <img src="docs/brand/icon-sockets.svg" width="22" height="22" align="top" alt="">&nbsp; Live updates over WebSockets | [WebSockets](docs/guides/websockets.md) |
| <img src="docs/brand/icon-tests.svg" width="22" height="22" align="top" alt="">&nbsp; Test helpers for requests and sockets | [Testing](docs/guides/testing.md) |
| <img src="docs/brand/icon-models.svg" width="22" height="22" align="top" alt="">&nbsp; Models and migrations, through Grant and Micrate | [Models](https://amberframework.org/docs/v2/guides/models/grant) |

**In preview:** sign-in generators and native apps. **On the roadmap:** [see what's next](https://amberframework.org/roadmap/).

## Speed

<p align="center">
<picture>
  <source media="(max-width: 600px) and (prefers-color-scheme: dark)" srcset="docs/brand/speed-phone-dark.svg">
  <source media="(max-width: 600px)" srcset="docs/brand/speed-phone-light.svg">
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/speed-dark.svg">
  <img src="docs/brand/speed-light.svg" width="100%" alt="Requests per second over HTTPS on a $4 server. GET: Kemal 27,548, Amber 27,103, Go net/http 21,577, Node Fastify 11,135, Phoenix 4,784, Rails 1,169. Checked JSON POST: Go net/http 14,629, Kemal 14,030, Amber 12,223, Node Fastify 5,774, Phoenix 2,997, Rails 918.">
</picture>
</p>

Measured December 4, 2026 with 2.0.0&#8209;beta.17: the app `amber new --tls` makes, on DigitalOcean's smallest server (1 vCPU, 512 MB), with TLS 1.3 and 16 connections. Each bar is the median run. [Method, ranges and every result](benchmarks/digitalocean/round28/AC6/RESULTS.md), including where Amber loses.

## Meet the crew

<p align="center">
  <a href="https://amberframework.org/characters/amber"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/brand/crew-amber-dark.svg"><img src="docs/brand/crew-amber-light.svg" width="156" alt="Amber: the framework"></picture></a>
  <a href="https://amberframework.org/characters/grant"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/brand/crew-grant-dark.svg"><img src="docs/brand/crew-grant-light.svg" width="156" alt="Grant: your database"></picture></a>
  <a href="https://amberframework.org/characters/gemma"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/brand/crew-gemma-dark.svg"><img src="docs/brand/crew-gemma-light.svg" width="156" alt="Gemma: your files"></picture></a>
  <a href="https://github.com/amberframework/mica"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/brand/crew-mica-dark.svg"><img src="docs/brand/crew-mica-light.svg" width="156" alt="Mica: reads the input"></picture></a>
  <a href="https://github.com/amberframework/beryl"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/brand/crew-beryl-dark.svg"><img src="docs/brand/crew-beryl-light.svg" width="156" alt="Beryl: keeps it safe"></picture></a>
</p>

Amber leads. The others are the libraries behind your app.

Your coding agent can join too. Every new app comes with Amber's guides and connects Claude Code and Codex to `amber-lsp`. [Set up your tools](https://github.com/amberframework/amber_cli/blob/main/docs/ONBOARDING.md) · [How Amber embraces AI](docs/how-amber-embraces-ai.md)

## Join in

<img src="docs/brand/icon-sockets.svg" width="22" height="22" align="top" alt="">&nbsp; **Ask:** [Discord](https://discord.gg/vwvP5zakSn) or [Discussions](https://github.com/amberframework/amber/discussions)

<img src="docs/brand/icon-read.svg" width="22" height="22" align="top" alt="">&nbsp; **Read:** [Amber V2 documentation](https://amberframework.org/docs/v2)

<img src="docs/brand/icon-build.svg" width="22" height="22" align="top" alt="">&nbsp; **Build:** [Contributing guide](.github/CONTRIBUTING.md), with pull requests to `v2-dev`

<img src="docs/brand/icon-manners.svg" width="22" height="22" align="top" alt="">&nbsp; **Our manners:** [Code of conduct](.github/CODE_OF_CONDUCT.md) and [Amber's philosophy](.github/AMBER_PHILOSOPHY.md)

> [!CAUTION]
> **Found a security problem?** [Report it privately](https://github.com/amberframework/amber/security/advisories/new), so it can be fixed before it is public.

<details>
<summary><b>I have an Amber 1.x app</b></summary>
<br>

Amber 1.x is deprecated and takes no more changes. Its last release is [v1.5.0](https://github.com/amberframework/amber/releases/tag/v1.5.0), on the [`master`](https://github.com/amberframework/amber/tree/master) branch. The [migration guide](docs/migration-guide.md) moves an app to V2, and the [1.4.1 documentation](https://amberframework.org/docs/v1.4.1) stays online.

</details>

<details>
<summary><b>Add Amber to a Crystal app I already have</b></summary>
<br>

```yaml
dependencies:
  amber:
    github: amberframework/amber
    version: 2.0.0-beta.19
```

Then run `shards install` and follow [routing](docs/guides/routing.md) and [configuration](docs/guides/configuration.md).

</details>

<details>
<summary><b>Show that my project uses Amber</b></summary>
<br>

[![Amber Framework](https://img.shields.io/badge/using-amber_framework-orange.svg)](https://amberframework.org/)

```markdown
[![Amber Framework](https://img.shields.io/badge/using-amber_framework-orange.svg)](https://amberframework.org/)
```

</details>

## Who runs Amber

<img src="docs/brand/icon-build.svg" width="22" height="22" align="top" alt="">&nbsp; **Lead maintainer:** [crimson-knight](https://github.com/crimson-knight) builds Amber today and is responsible for it.

<img src="docs/brand/icon-schemas.svg" width="22" height="22" align="top" alt="">&nbsp; **Backed by:** [AgentC Consulting](https://agentc.consulting) funds the work and supports Amber.

<img src="docs/brand/icon-manners.svg" width="22" height="22" align="top" alt="">&nbsp; **Recent contributors:** [renich](https://github.com/renich), [tcoatswo](https://github.com/tcoatswo) and [you, next](.github/CONTRIBUTING.md).

Amber began in 2017 with an earlier team, and we thank [everyone who has contributed](https://github.com/amberframework/amber/graphs/contributors).

[MIT license](LICENSE)

<p align="center">
<a href="https://amberframework.org">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/amber-lockup-dark.svg">
  <img src="docs/brand/amber-lockup-light.svg" height="64" alt="Amber Framework">
</picture>
</a>
</p>
