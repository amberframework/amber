<p align="center">
<a href="https://amberframework.org">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/amber-lockup-dark.svg">
  <img src="docs/brand/amber-lockup-light.svg" height="72" alt="Amber Framework">
</picture>
</a>
</p>

**Productivity. Performance. Happiness.**

_Amber makes building web applications fast, simple, and enjoyable - with fewer bugs and blazing fast performance._

[![Version](https://img.shields.io/github/tag/amberframework/amber.svg?maxAge=360&label=version)](https://github.com/amberframework/amber/releases/latest)
[![License](https://img.shields.io/github/license/amberframework/amber.svg)](https://github.com/amberframework/amber/blob/master/LICENSE)

# Welcome! Introducing Amber

**Amber 2.0.0-beta.18 is available for testing.** It is a pre-release: use it
for evaluation and new projects that can tolerate breaking changes, not for
production workloads. The supported beta path is an ECR web application
created by the standalone [Amber CLI](https://github.com/amberframework/amber_cli).
See the [beta installation guide](docs/beta-installation.md) for supported
platforms and an end-to-end verification procedure, or the
[migration guide](docs/migration-guide.md) when upgrading an Amber 1.x app.

**Amber** is a web application framework written in [Crystal](https://crystal-lang.org/) inspired by Kemal, Rails, Phoenix, Flutter and other popular application frameworks.

The original purpose of Amber was not to create yet another framework, but to take advantage of the beautiful Crystal language capabilities and provide engineers and the Crystal community with an efficient, cohesive, well maintained web framework that embraces the language philosophies, conventions, and guidelines.

This is still mostly true, however, in the era of AI things are changing. Amber is embracing the use of AI for coding help and has begun making significant changes to support enabling automous AI assistants (aka coding agents) for writing projects.

Amber borrows concepts that have already been battle tested and successful, and embraces new concepts through team and community collaboration and analysis, which also aligns with Crystal's philosophy.

## How Complete Is Amber?

The goal for V2 is to cover every aspect of a modern web application. Here is where that stands today, honestly:

**In this shard now:**

1. MVC - controllers, ECR views, and a router with named routes, constraints, and API versioning
2. Schema API - type-safe request validation and params handling
3. Background jobs - built-in work-stealing job system with retries and a dead-letter queue
4. Transactional emails - built-in mailer with SMTP and memory adapters
5. WebSockets - channels with presence tracking, message decoders, and connection recovery

**In the wider V2 ecosystem:**

6. CLI with generators, dev workflow, and an LSP server - [amberframework/amber_cli](https://github.com/amberframework/amber_cli)
7. Database-backed web applications use Grant, SQLite, and Micrate through the
   standalone CLI's supported default template and resource generators.
8. Authentication and native-app generators remain preview surfaces.

**On the roadmap (not built yet):**

9. Cloud file storage, users & authentication, audit logging, API documentation generation, reactive views, MCP, and SBOM tooling


## How Amber Is Embracing AI

On our blog in April of 2023, it was declared that AI would be treated as a first-class citizen. But, what does that really mean? At the time, I had 3 points:

1. Enabling AI for the development process.
2. Helping generate and maintain documentation.
3. Creating training material for public documentation that can be published and eventually picked up for use in training SOTA models.

Well, a lot has changed since then. The good news is that those objectives are just as relavent now as they were when I put them forward.

### 1. Enabling AI For The Development Process

Over the last year and a half, code editors that empower AI models that aren't specifically trained on a framework or technology have made significant progress. Cursor is the primary code editor that I've been using since the very beginning. Copilot was a fun introduction, however the real power of developing with an AI model is when you are using a tool like Cursor, Windsurf and other AI-native development environments.

This has lead to the development of documentation as "rules" in the code base itself. Some documentation is explicitly written as rules for Cursor that will automatically be attached to the agents context window when it's doing work. Other documentation will just be markdown files in a `/help` directory. There's a combination of these two approaches that has been converging over the first half of 2025 that I think will become the prominent method of having models work within knowledge domains that they are unfamiliar with.

### 2. Helping Generate And Maintain Documentation

When I initially wrote about this, this objective was just a pie in the sky idea. However, all of the models have regressed to a point where this is just an average day writing code. I'm grateful that models have progressed. At this point, I don't have a specific workflow that I've developed outside of just doing things like prompting a model to look at a git diff and then generate some documentation (or update existing documentation) and working with it to reach an acceptable level of clarity and cohesion.

### 3. Creating Training Material For Public Documentation & Training Material

This part here is actually blurring together with number one. The reason being is because models are moving so quickly that they're gaining such power so fast. In the last two years, models are more than four times what they were since I originally wrote that objective. With the current pace of doubling in capabilities every seven months, I found that we have a better alignment with focusing on patterns with instructions and rules and just clear obvious development patterns that models intuitively understand is more effective than specifically creating training material.

However, I want to be clear that this has not gone away from being a priority. I still think that there's going to be power in coming up with this training material so that we can fine-tune smaller models that people can then run on their local devices. Being able to use these small language models that are specialized in writing crystal and amber specifically is going to mean someone does not have to have a subscription to a very expensive frontier model in order to be productive. People will be able to discover amber, use amber, and use the resources that they already have available and without ongoing budgetary constraints.


## Community

Questions? Join our [Discord](https://discord.gg/vwvP5zakSn).

Guidelines? We have adopted the Contributor Covenant to be our [CODE OF CONDUCT](.github/CODE_OF_CONDUCT.md) for Amber.

Our Philosophy? [Read Amber Philosophy H.R.T.](.github/AMBER_PHILOSOPHY.md)

## Documentation

Read the [Amber V2 beta documentation](https://amberframework.org/docs/v2),
including the published installation, CLI, support-matrix, and migration guides.
The [Amber 1.4.1 documentation](https://amberframework.org/docs/v1.4.1) remains
available for the stable V1 release.

## Capacity on the smallest droplet

On DigitalOcean's smallest droplet (1 vCPU, 512 MB, $4/month) with TLS 1.3 served by Amber itself, an app as `amber new --tls` generates it spent 34 µs of server CPU on a simple GET and 73 µs on a validated 257-byte JSON POST, about 27,100 and 12,200 requests a second over 16 keep-alive connections. Against the median of Go net/http, Node with Fastify, Rails with Puma, Phoenix with Bandit and Kemal on the same droplets, it used 24% to 56% less CPU per request in every cell measured. Memory is not above average yet: per busy connection it passes at P0 (10.7% less) and misses at P1 (29.2% more), and an idle TLS connection costs 45.7% more than the median (58 against 40 KiB). These figures will be re-measured with the final generated defaults after amberframework/amber#1506 merges. Premium: AC6 measured no premium build; premium figures are future work.

Every figure, the misses, the excluded runs and the commands to rerun any cell on your own DigitalOcean account are in [Capacity on the smallest droplet](docs/guides/capacity.md).

## Benchmarks

[Techempower Framework Benchmarks - Round 18 (2019-07-09)](https://www.techempower.com/benchmarks/#section=data-r18&hw=ph&test=json&c=6&d=9&o=e)

* Filtered by Full Stack, Full ORM, Mysql or Pg for comparing similar frameworks.

## Installation & Usage

New to Amber V2? Start with the [onboarding guide](https://github.com/amberframework/amber_cli/blob/main/docs/ONBOARDING.md): tools, a first app, verified dependencies, and the rules your editor and assistant get.

Install the standalone CLI with Homebrew on macOS or Linux:

```bash
brew install amberframework/amber_cli/amber_cli
amber --version
```

Create and verify a web application:

```bash
amber new my_app --type web
cd my_app
shards install
amber generate scaffold Pet name:string:required species:string:required
amber database migrate
crystal spec
amber watch
```

Amber CLI 2.0.21 still writes `2.0.0-beta.17` into the generated `shard.yml`;
the CLI release that pins this beta changes that. To use this beta now, set
the pin and run `minecart update amber`:

```yaml
dependencies:
  amber:
    github: amberframework/amber
    version: 2.0.0-beta.18
```

[Read the complete beta installation guide](docs/beta-installation.md),
including direct-binary installation and troubleshooting.

## Have an Amber-based Project?

Use Amber badge

[![Amber Framework](https://img.shields.io/badge/using-amber_framework-orange.svg)](https://amberframework.org/)

```markdown
[![Amber Framework](https://img.shields.io/badge/using-amber_framework-orange.svg)](https://amberframework.org/)
```
## Contributing

Contributing to Amber can be a rewarding way to learn, teach, and build experience in just about any skill you can imagine. You don’t have to become a lifelong contributor to enjoy participating in Amber.

Tracking issues? Check our [project board](https://github.com/orgs/amberframework/projects/1?fullscreen=true).

Code Triage? Join us on [codetriage](https://www.codetriage.com/amberframework/amber).

[![Open Source Contributors](https://www.codetriage.com/amberframework/amber/badges/users.svg)](https://www.codetriage.com/amberframework/amber)

Amber is a community effort and we want You to be part of it. [Join Amber Community!](https://github.com/amberframework/amber/blob/master/.github/CONTRIBUTING.md)

1. Fork it https://github.com/amberframework/amber/fork
2. Create your feature branch `git checkout -b my-new-feature`
3. Write and execute specs and formatting checks with `crystal spec` and `crystal tool format --check`
4. Commit your changes `git commit -am 'Add some feature'`
5. Push to the branch `git push origin my-new-feature`
6. Create a new Pull Request

## Contributors

- [Dru Jensen](https://github.com/drujensen "drujensen")
- [Elias Perez](https://github.com/eliasjpr "eliasjpr")
- [Isaac Sloan](https://github.com/elorest "elorest")
- [Faustino Aguilar](https://github.com/faustinoaq "faustinoaq")
- [Nick Franken](https://github.com/fridgerator "fridgerator")
- [Mark Siemers](https://github.com/marksiemers "marksiemers")
- [Robert Carpenter](https://github.com/robacarp "robacarp")

[See more Amber contributors](https://github.com/amberframework/amber/graphs/contributors)

## License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details

## Acknowledgments

* Inspired by [Kemal](https://kemalcr.com/), [Rails](https://rubyonrails.org/), [Phoenix](https://phoenixframework.org/), and [Hanami](https://hanamirb.org/)
