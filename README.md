<div align="center">
  <img src="assets/rooie.svg" alt="Rooie logo" width="128">
  <h1>Rooie</h1>
  <p><i>An Adorable Agent Harness</i></p>
</div>
<p align="center">
  <a href="https://github.com/ekjaisal/Rooie/releases"><img height="20" alt="GitHub Release" src="https://img.shields.io/github/v/release/ekjaisal/Rooie?color=66023C&label=Release&labelColor=141414&style=flat-square&logo=github&logoColor=F5F3EF&logoWidth=11"></a>
  <a href="https://github.com/ekjaisal/Rooie/blob/main/LICENSE"><img height="20" alt="License: AGPL-3.0-or-later" src="https://img.shields.io/badge/License-AGPL--3.0--or--later-66023C?style=flat-square&labelColor=141414&logoColor=F5F3EF&logo=data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCIgZmlsbD0iI0Y1RjNFRiI+PHBhdGggZD0iTTE0IDJINmMtMS4xIDAtMiAuOS0yIDJ2MTZjMCAxLjEuOSAyIDIgMmgxMmMxLjEgMCAyLS45IDItMlY4bC02LTZ6bTQgMThINlY0aDd2NWg1djExeiIvPjwvc3ZnPg=="></a>
  <a href="https://github.com/ekjaisal/Rooie/releases"><img height="20" alt="GitHub Downloads" src="https://img.shields.io/github/downloads/ekjaisal/Rooie/total?color=66023C&label=Downloads&labelColor=141414&style=flat-square&logo=data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCIgZmlsbD0iI0Y1RjNFRiI+PHBhdGggZD0iTTEyIDIwbC03LTcgMS40MS0xLjQxTDExIDE2LjE3VjRoMnYxMi4xN2w0LjU5LTQuNThMMTkgMTNsLTcgN3oiLz48L3N2Zz4=&logoColor=F5F3EF"></a>
  <a href="https://github.com/ekjaisal/Rooie/stargazers"><img height="20" alt="GitHub Stars" src="https://img.shields.io/github/stars/ekjaisal/Rooie?color=66023C&style=flat-square&labelColor=141414&logo=data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCIgZmlsbD0iI0Y1RjNFRiI+PHBhdGggZD0iTTEyIDJsMy4wOSA2LjI2TDIyIDkuMjdsLTUgNC44N2wxLjE4IDYuODhMMTIgMTcuNzdsLTYuMTggMy4yNUw3IDE0LjE0IDIgOS4yN2w2LjkxLTEuMDFMMTIgMnoiLz48L3N2Zz4=&logoColor=F5F3EF&label=Stars"></a>
</p>

Rooie is a lean, model- and provider-agnostic agent harness that works with any OpenAI-compatible Chat Completions endpoint, with no vendor-specific sign-in, gateway lock-in, or telemetry. It runs as a single native binary, with no runtime or package manager required.

Its built-in tools can find, read, and edit files, run terminal commands, use skills, connect to Model Context Protocol (MCP) servers, and delegate work to subagents. Output prints inline to the terminal’s scrollback, so scrolling, searching, and copying keep working.

`rooie acp` speaks the Agent Client Protocol (ACP) over `stdio`, for editors and other environments that support it. Conversations are saved under `~/.rooie/sessions/` (`%USERPROFILE%\.rooie\sessions\` on Windows).

Rooie is small but can munch through a lot, just like an adorable hamster.

## Installation

Rooie currently provides release builds for Windows x64, Linux (x64 and arm64), and macOS (x64 and arm64).

**Windows (PowerShell):**

```powershell
irm https://rooie.jaisal.in/install.ps1 | iex
```

Installs `rooie.exe` to `%USERPROFILE%\.local\bin\` and adds it to user `PATH`.

**Linux and macOS:**

```sh
curl -fsSL https://rooie.jaisal.in/install.sh | sh
```

Installs `rooie` to `~/.local/bin/` on Linux and macOS. If that directory is not already on `PATH`, the installer prints the line to add it to the shell profile.

Both scripts fetch the latest GitHub release, verify its SHA-256 checksum, and install `LICENSE` and `NOTICE` in the platform documentation directory. Alternatively, download an archive from the [Releases](https://github.com/ekjaisal/Rooie/releases/latest) page and extract it.

## Verification

A PGP-signed `SHA256SUMS` file is included with the release artefacts for integrity verification.

| Fingerprint | Key Server |
| --- | --- |
| `C4A8 E4F9 1650 7DD9 49D4 5DF8 B4ED 8851 B020 2101` | [keys.openpgp.org](https://keys.openpgp.org) |

## Configure a Model Provider

Run `rooie setup` to create a commented template at `~/.rooie/settings.toml`, then edit it. A minimal configuration looks like this:

```toml
provider = "my-provider"

[providers.my-provider]
display_name = "My Provider"
base_url = "https://api.example.com/v1"
api_key_env = "MY_PROVIDER_API_KEY"
default_model = "example-model"
models = ["example-model", "example-model-light"]
```

Each provider needs a `base_url`, and can list its models with `models = [...]`. Display names and capabilities such as context window, output limit, tool use, vision and reasoning effort levels are fetched from the provider when available and cached. Use `rooie models --refresh` to update the cache, or add optional `[providers.<id>.model_overrides."<model-id>"]` entries to override display names, capabilities or `reasoning_efforts` manually. Reasoning effort can be changed with `--effort`, `/model`, `/settings`, or the `effort` config option in ACP clients.

Set `api_key_env` to the environment variable holding its bearer API key, or omit it for a local server that needs no authentication (for example Ollama at `http://localhost:11434/v1`). If a provider expects a session identifier header other than the default `x-session-id`, set `session_header` in its provider entry.

Set the environment variable named by `api_key_env` before starting Rooie. You can also choose a provider or model per run:

```bash
rooie --provider my-provider --model example-model
ROOIE_MODEL=example-model rooie ask "summarize the failing tests"
```

If more than one provider is defined, the first one in `providers` is the default unless `provider` in settings or `--provider` says otherwise.

## Usage

```bash
cd your-project
rooie
```

Enter a prompt, or run `/help` to browse interactive commands. To send one request without the interactive shell:

```bash
rooie ask "explain the changes in this repository"
rooie ask --json "summarise the failing tests" | jq -r .final_output
```

Useful commands:

- `rooie status --json` prints configuration and runtime information.
- `rooie about --json` prints version, copyright, licence, and documentation paths.
- `rooie doctor` runs local health checks.
- `rooie models` lists the active provider's models with friendly display names.
- `rooie provider <name>` selects a configured provider.
- `rooie permissions` shows the permission mode and rules.

## Extend Rooie

- **Skills:** Rooie loads skills from `.rooie/skills`, `skills/`, and `~/.rooie/skills`.
- **MCP servers:** Manage them with `rooie mcp` or `/mcp` inside the session.
- **Project instructions:** Rooie follows `AGENTS.md` in the project, nested `AGENTS.md` files, and `~/.rooie/AGENTS.md`.

## Building from Source

### Build Prerequisites

1. [Zig Compiler](https://ziglang.org/download) 0.16.0

### Build Instructions

1. **Clone the repository** and navigate into the project directory.

2. **Compile for the host platform** (Linux, macOS, or Windows):

   ```bash
   zig build
   ```

   The compiled executable is placed in `zig-out/bin/` (`rooie.exe` on Windows).

3. **Cross-compile release binaries:**

   ```bash
   zig build release
   ```

   This produces `ReleaseSafe` binaries for `linux-x64`, `linux-arm64`, `macos-x64`, `macos-arm64`, and `windows-x64` under `zig-out/`. Run `scripts/make_release.bat` on Windows to package them into archives under `releases/`.

## Acknowledgements

Rooie is an independent fork of [fx](https://github.com/vercel-labs/fx) by [Vercel Labs](https://vercel.com/labs). It is not affiliated with the upstream project and modifies it significantly. Rooie is written in [Zig](https://ziglang.org). The interface sound recipes are from [cuelume](https://github.com/Danilaa1/cuelume), and the generated Unicode lookup tables use data from the [Unicode Consortium](https://unicode.org). See the [NOTICE](NOTICE) file for upstream and third-party licences and attributions.

The project has benefited significantly from [DeepSeek V4.1 Flash 1214](https://huggingface.co/deepseek-ai/DeepSeek-V4.1-Flash-1214)’s assistance with collaborative ideation, code generation, testing, and refactoring, run through [OpenCode](https://opencode.ai) and [Rooie](https://rooie.jaisal.in) itself.

## License

Copyright © 2026 [Jaisal E. K.](https://jaisal.in)

Rooie is free software: you can redistribute it and/or modify it under the terms of the [GNU Affero General Public License](https://www.gnu.org/licenses/agpl-3.0.en.html) as published by the [Free Software Foundation](https://www.fsf.org), either version 3 of the License, or (at your option) any later version.

Rooie is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the [GNU Affero General Public License](LICENSE) for more details.

>[!Note]
>Portions derived from [fx](https://github.com/vercel-labs/fx) are under the [Apache License, Version 2.0](https://www.apache.org/licenses/LICENSE-2.0.txt) and Copyright © 2025 [Vercel, Inc.](https://vercel.com/labs) and [fx](https://github.com/vercel-labs/fx) contributors. The Rooie project does not claim copyright over the upstream code, which is licensed under its own terms.
