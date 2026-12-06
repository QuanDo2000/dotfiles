# AI tools and configuration

## Agent instructions and skills

The [AI install manifest](../config/shared/ai/install-manifest.json) defines
the mappings for both Unix and Windows. Dotfiles manages these files
independently, only when their sources exist:

| Source in `config/shared/ai/` | Destination under the user's home |
| --- | --- |
| `AGENTS.md` | `.pi/agent/AGENTS.md` |
| `SOUL.md` | `.hermes/SOUL.md` |

Edit the sources in dotfiles. Home Manager links them on Unix and refuses to
overwrite a conflicting local file. On Windows, AI setup and updates copy them
and retain a sibling backup when replacing a different file. An absent source
is skipped; Home Manager retires its own link, while Windows leaves prior
copies in place.

To sync a skill, commit a directory with a `SKILL.md` and any supporting files:

| Source directory | Destination under the user's home |
| --- | --- |
| `config/shared/ai/skills/<name>/` | `.agents/skills/<name>/` |
| `config/shared/ai/hermes/skills/<name>/` | `.hermes/skills/<name>/` |

Dotfiles manages only the named skill directories, not the whole skills root.
Home Manager links each skill and refuses conflicting directories. Windows
copies each skill, saves replacements in `%LOCALAPPDATA%\dotfiles\skill-backups`,
and leaves old copies in place if their source is later removed. A missing
source directory or one with no skills installs nothing. Local skills with
other names, including Rex's separately installed skill, stay untouched.
Chat sessions and credentials remain native.

## Hermes fast mode

Fast mode is configured in Hermes itself. Set `service_tier` under `agent` in
`~/.hermes/config.yaml`:

```yaml
agent:
  service_tier: fast
```

Pi does not inherit this setting when launched from Hermes. Home Manager removes
the old Pi extension link on activation. On Windows, Pi config sync moves the
old extension to a backup outside Pi's extension directory.

## Pi provider login (Mac and Windows)

Full setup (`dotfile all` or `./dotfile.ps1 all`) checks Pi's Codex subscription
and OpenRouter authentication after installation. Already-ready credentials are
left alone. When a login is missing, setup uses plain terminal prompts rather
than opening Pi's full-screen interface. Codex offers its native browser or
headless device-code login; OpenRouter asks for its API key with input hidden.
Complete the browser approval or terminal prompt and setup checks both providers
again automatically. Ctrl+C cancels. Pi's installed native authentication and
locked credential store own the login and persistence; no credentials are copied
between applications or machines, and the standalone development CLI's basic
`auth.json` writer is not used.

To finish authentication independently, run `dotfile pi-auth` on Mac or
`./dotfile.ps1 pi-auth` on Windows. This does not install/update packages or
change model defaults. Noninteractive runs report missing logins and fail rather
than claim authentication succeeded; updates do not start login.
The shared model shortlist contains only Codex subscription and OpenRouter
routes. After updating an existing machine, apply the configuration through the
normal setup flow; an already-running Pi session may need restarting. Resumed
sessions that explicitly selected Vercel need switching to a configured model.
Readiness checks do not send inference requests or prove provider key validity.
