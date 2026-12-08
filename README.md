<a href="#start">
<picture>
  <source media="(max-width: 600px) and (prefers-color-scheme: dark)" srcset="docs/brand/hero-phone-dark.svg">
  <source media="(max-width: 600px)" srcset="docs/brand/hero-phone-light.svg">
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/hero-dark.svg">
  <img src="docs/brand/hero-light.svg" width="100%" alt="Amber, the Crystal web framework. Build the business. Not the boilerplate. Amber, the framework's lead, sits at a desk and holds out a hand. A terminal types amber generate scaffold Pet and shows what it writes: model, migration, controller, schema, views and specs.">
</picture>
</a>

<br>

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
amber new my_app --type web
cd my_app
amber generate scaffold Pet name:string:required species:string:required adopted:bool
amber database migrate
amber watch
```

Open <http://localhost:3000> for your first page, and `/pets` for the feature you just made.

> [!IMPORTANT]
> **Amber 2.0.0-beta.19 is a beta.** Use it to try Amber and for new projects that can take breaking changes. Wait for the final release before you run production on it.
> Check that your app's `shard.lock` lists `amber` at 2.0.0-beta.19. If it lists an older one, [move it up](docs/getting-started.md#create-the-application).

[Installation guide](docs/beta-installation.md) · [First app, step by step](docs/getting-started.md) · [Coming from Amber 1.x](docs/migration-guide.md)

<img src="docs/img/first-page.jpg" width="100%" alt="The first page of a new Amber app in a browser. It says: Your new idea starts here. A card lists the first edits to make.">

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

```mermaid
flowchart TD
    request(["Request"]) --> router["Router"]
    router --> pipes["Pipes<br/>sessions, CSRF"]
    pipes --> schema{"Schema"}
    schema -->|fits| action["Your action"]
    schema -->|does not fit| refused["422, with reasons"]
    action --> page(["Page or JSON"])
    classDef step fill:#FFFDF9,stroke:#D9AD7E,color:#211914
    classDef ends fill:#FFC777,stroke:#A93D08,color:#211914
    classDef yours fill:#F47A16,stroke:#A93D08,color:#211914
    class router,pipes,schema,refused step
    class request,page ends
    class action yours
```

## What's inside

| | What you get | Guide |
|---|---|---|
| <img src="docs/brand/icon-routes.svg" width="24" alt=""> | Routes, controllers and ECR views | [Routing](docs/guides/routing.md) |
| <img src="docs/brand/icon-schemas.svg" width="24" alt=""> | Requests checked before your code runs | [Schemas](docs/guides/schema-api.md) |
| <img src="docs/brand/icon-jobs.svg" width="24" alt=""> | Background jobs with retries | [Jobs](docs/guides/background-jobs.md) |
| <img src="docs/brand/icon-mail.svg" width="24" alt=""> | Email over SMTP | [Mailer](docs/guides/mailer.md) |
| <img src="docs/brand/icon-sockets.svg" width="24" alt=""> | Live updates over WebSockets | [WebSockets](docs/guides/websockets.md) |
| <img src="docs/brand/icon-tests.svg" width="24" alt=""> | Test helpers for requests and sockets | [Testing](docs/guides/testing.md) |
| <img src="docs/brand/icon-models.svg" width="24" alt=""> | Models and migrations, through Grant and Micrate | [Models](https://amberframework.org/docs/v2/guides/models/grant) |

**In preview:** sign-in generators and native apps. **On the roadmap:** [see what's next](https://amberframework.org/roadmap/).

## Speed

<picture>
  <source media="(max-width: 600px) and (prefers-color-scheme: dark)" srcset="docs/brand/speed-phone-dark.svg">
  <source media="(max-width: 600px)" srcset="docs/brand/speed-phone-light.svg">
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/speed-dark.svg">
  <img src="docs/brand/speed-light.svg" width="100%" alt="Requests per second over HTTPS on a $4 server. GET: Kemal 27,548, Amber 27,103, Go net/http 21,577, Node Fastify 11,135, Phoenix 4,784, Rails 1,169. Checked JSON POST: Go net/http 14,629, Kemal 14,030, Amber 12,223, Node Fastify 5,774, Phoenix 2,997, Rails 918.">
</picture>

<br>

Measured December 4, 2026 with 2.0.0&#8209;beta.17: the app `amber new --tls` makes, on DigitalOcean's smallest server (1 vCPU, 512 MB), with TLS 1.3 and 16 connections. Each bar is the median run. [Method, ranges and every result](benchmarks/digitalocean/round28/AC6/RESULTS.md), including where Amber loses.

## Meet the crew

<p align="center">
  <a href="https://amberframework.org/characters/amber"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/brand/crew-amber-dark.svg"><img src="docs/brand/crew-amber-light.svg" width="156" alt="Amber: the framework"></picture></a>
  <a href="https://amberframework.org/characters/grant"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/brand/crew-grant-dark.svg"><img src="docs/brand/crew-grant-light.svg" width="156" alt="Grant: your database"></picture></a>
  <a href="https://amberframework.org/characters/gemma"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/brand/crew-gemma-dark.svg"><img src="docs/brand/crew-gemma-light.svg" width="156" alt="Gemma: your files"></picture></a>
  <a href="https://github.com/amberframework/mica"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/brand/crew-mica-dark.svg"><img src="docs/brand/crew-mica-light.svg" width="156" alt="Mica: reads the input"></picture></a>
  <a href="https://github.com/amberframework/beryl"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/brand/crew-beryl-dark.svg"><img src="docs/brand/crew-beryl-light.svg" width="156" alt="Beryl: keeps it safe"></picture></a>
</p>

Each one is a library Amber works with. Your coding agent can join too: every new app comes with Amber's guides and connects Claude Code and Codex to `amber-lsp`. [Set up your tools](https://github.com/amberframework/amber_cli/blob/main/docs/ONBOARDING.md) · [How Amber embraces AI](docs/how-amber-embraces-ai.md)

## Join in

- **Ask:** [Discord](https://discord.gg/vwvP5zakSn) or [Discussions](https://github.com/amberframework/amber/discussions)
- **Read:** [Amber V2 documentation](https://amberframework.org/docs/v2)
- **Build:** [Contributing guide](.github/CONTRIBUTING.md), with pull requests to `v2-dev`
- **Our manners:** [Code of conduct](.github/CODE_OF_CONDUCT.md) and [Amber's philosophy](.github/AMBER_PHILOSOPHY.md)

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

## Thank you

Amber was built by [Dru Jensen](https://github.com/drujensen), [Elias Perez](https://github.com/eliasjpr), [Isaac Sloan](https://github.com/elorest), [Faustino Aguilar](https://github.com/faustinoaq), [Nick Franken](https://github.com/fridgerator), [Mark Siemers](https://github.com/marksiemers), [Robert Carpenter](https://github.com/robacarp) and [many more](https://github.com/amberframework/amber/graphs/contributors). It was inspired by [Kemal](https://kemalcr.com/), [Rails](https://rubyonrails.org/), [Phoenix](https://phoenixframework.org/) and [Hanami](https://hanamirb.org/).

[MIT license](LICENSE)

<p align="center">
<a href="https://amberframework.org">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/amber-lockup-dark.svg">
  <img src="docs/brand/amber-lockup-light.svg" height="64" alt="Amber Framework">
</picture>
</a>
</p>
