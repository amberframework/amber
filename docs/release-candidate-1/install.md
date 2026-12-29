# Install Amber for the web

Use Apple Silicon on macOS or x86-64 or ARM64 on Linux.
Start with Git and a terminal.
Stop at the first failed command.
Choose one way to install the tools.
The CLI runs on your machine.
Each app selects its own Amber framework version.

This walkthrough targets Amber CLI **2.0.35**, Crystal Alpha **1.22.3-incremental-12** and Minecart **2025.11.25.15**.
If your installer still offers an earlier CLI, wait for the matching release to try this walkthrough.

## Homebrew

Use Homebrew 7 or newer on Apple Silicon macOS or x86-64 Linux.
On ARM64 Linux, use the archive instructions below.
The underscore in `amber_cli` matters.
Check that the [CLI formula](https://github.com/amberframework/homebrew-amber_cli/blob/main/Formula/amber_cli.rb) names 2.0.35 before installing.
Trust the three formulas so Homebrew can load them.
Homebrew checks each package against the SHA-256 in its formula.

```bash
brew tap crimson-knight/agent-crystal
brew tap amberframework/amber_cli
brew trust --formula crimson-knight/agent-crystal/agent-crystal amberframework/amber_cli/minecart amberframework/amber_cli/amber_cli
brew install amberframework/amber_cli/amber_cli
```

This installs `amber`, the `amber-lsp` language server, the compiler, Minecart and the libraries for a new web app.
If you already use these taps and have the CLI installed, update it instead.

```bash
brew update
brew upgrade amberframework/amber_cli/amber_cli
```

Continue with [Check the tools](#check-the-tools).

## CLI release archives

The CLI archive supplies the two commands and their support files.
You need Git, curl, tar, native development libraries and a working C linker.
For the compiler and Minecart archives on Linux, use glibc 2.38 or newer.
For PostgreSQL console access, put `psql` on your path.

Start in a new, empty folder.
Run **one** of the next three lines to select your machine.

**Apple Silicon macOS**

```bash
platform=darwin-arm64
```

**Linux x86-64**

```bash
platform=linux-x86_64
```

**Linux ARM64**

```bash
platform=linux-arm64
```

### Compiler and Minecart

Skip this step if you already have the two versions above.
Use the same terminal for all the archive steps.
Stop if any download fails.

```bash
base=https://github.com/crimson-knight
curl -fLO "$base/crystal/releases/download/v1.22.3-incremental-12/crystal-alpha-$platform.tar.gz"
curl -fLO "$base/shards/releases/download/v2025.11.25.15/minecart-$platform.tar.gz"
```

Check both files.

**macOS**

```bash
shasum -a 256 "crystal-alpha-$platform.tar.gz" "minecart-$platform.tar.gz"
```

**Linux**

```bash
sha256sum "crystal-alpha-$platform.tar.gz" "minecart-$platform.tar.gz"
```

Compare each line with the entry for your platform in the `SHA256SUMS` attachments for [Crystal Alpha](https://github.com/crimson-knight/crystal/releases/tag/v1.22.3-incremental-12) and [Minecart](https://github.com/crimson-knight/shards/releases/tag/v2025.11.25.15).
Continue only if both hashes match.
Choose a fresh installation folder.
These commands use a folder under your home directory.

```bash
prefix="$HOME/agent-crystal/1.22.3-incremental-12"
mkdir -p "$prefix"
tar xzf "crystal-alpha-$platform.tar.gz" -C "$prefix"
tar xzf "minecart-$platform.tar.gz" -C "$prefix/bin"
export PATH="$prefix/bin:$PATH"
export CRYSTAL=crystal-alpha
```

Keep the prefix and both export lines in your shell startup file for future terminals.

### Amber CLI

Download the CLI archive and its checksum in the same terminal.

```bash
version=v2.0.35
asset="amber_cli-${platform}.tar.gz"
curl -fLO "https://github.com/amberframework/amber_cli/releases/download/${version}/${asset}"
curl -fLO "https://github.com/amberframework/amber_cli/releases/download/${version}/${asset}.sha256"
```

Compare the digest in the checksum file with the one for your archive on the [CLI release page](https://github.com/amberframework/amber_cli/releases/tag/v2.0.35).
Stop if either download failed or the digests differ.
Now check the archive itself.

**macOS**

```bash
shasum -a 256 -c "${asset}.sha256"
```

**Linux**

```bash
sha256sum -c "${asset}.sha256"
```

Continue only when the named archive reads `OK` and its digest matches the published release table.
Make sure `/usr/local/bin` is on your `PATH`.
If writing to `/usr/local` requires administrator access, prefix only the five `install` lines with `sudo`.

```bash
tar -xzf "${asset}"
install -d -m 0755 /usr/local/bin
install -m 0755 amber amber-lsp /usr/local/bin/
install -d -m 0755 /usr/local/share/amber_cli/api
install -m 0644 share/amber_cli/api/crystal.yml /usr/local/share/amber_cli/api/
install -m 0644 checksums.txt /usr/local/share/amber_cli/
```

## Check the tools

```bash
git --version
amber --version
amber-lsp --version
minecart --version
crystal-alpha --version
```

Check the CLI version on both Amber lines.
The language server also prints its own version.
Crystal Alpha reports the base Crystal version, 1.22.3.
With Homebrew, check the full compiler package version too.

```bash
brew list --versions agent-crystal
```

If an old CLI still answers, find the executable your shell uses.

```bash
command -v amber
```

Put the intended installation first on your path.
[Build a first app](first-app.md) or [upgrade a beta app](upgrade.md).
