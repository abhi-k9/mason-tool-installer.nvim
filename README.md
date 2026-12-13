# mason-tool-installer.nvim

Keep a list of command-line tools in your Neovim config. Mason installs missing
tools, enforces version pins and can check for updates on startup. This fork is
maintained at [abhi-k9/mason-tool-installer.nvim](https://github.com/abhi-k9/mason-tool-installer.nvim).

**Requires Neovim 0.12.0 or newer.** Neovim 0.12 and 0.13 are tested with
[mason.nvim](https://github.com/mason-org/mason.nvim) v1 and v2.
Open `:help mason-tool-installer` for the [full reference](doc/mason-tool-installer.txt).

## Quick start

Add this [lazy.nvim](https://github.com/folke/lazy.nvim) spec to install StyLua
and ShellCheck on the next startup.

```lua
{
  'abhi-k9/mason-tool-installer.nvim',
  dependencies = { { 'mason-org/mason.nvim', opts = {} } },
  opts = { ensure_installed = { 'stylua', 'shellcheck' } },
}
```

With vim-plug, add both plugins and run `:PlugInstall`.

```vim
Plug 'mason-org/mason.nvim'
Plug 'abhi-k9/mason-tool-installer.nvim'
```

When configuring the plugins yourself, set up Mason first. Use the package
names shown by `:Mason`.

```lua
require('mason').setup()
require('mason-tool-installer').setup {
  ensure_installed = {
    'shellcheck',
    { 'stylua', version = '^2.0.0', auto_update = true },
    { 'golangci-lint', version = 'v1.64.8' },
    { 'clang-format', system = true },
    { 'bash-language-server', condition = function() return vim.fn.executable('npm') == 1 end },
  },
}
```

Run `:MasonToolsInstall` to apply changes immediately. Check `:messages` for
individual results and `:MasonLog` for the installer log.

## Commands

| Command | What it does |
| --- | --- |
| `:MasonToolsInstall` | Installs missing tools and corrects versions outside their pin or range. |
| `:MasonToolsUpdate` | Also updates unpinned tools and selects the newest stable release in each range. |
| `:MasonToolsInstallSync` | Runs Install and waits for completion. |
| `:MasonToolsUpdateSync` | Runs Update and waits for completion. |
| `:MasonToolsClean --dry-run` | Lists the global packages that Clean would remove. |
| `:MasonToolsClean` | Uninstalls unlisted global packages from the cached registry. |
| `:checkhealth mason-tool-installer` | Checks Mason setup, names, aliases and conflicting options using cached data. |

### Preview cleanup first

**An explicit `ensure_installed = {}` makes every registered global package
eligible for removal.** Run `:MasonToolsClean --dry-run` after all your plugins
have registered their tools. Clean protects listed packages even when a
condition or system executable skips installation. It leaves custom locations
and packages missing from the registry alone.

Clean checks the entire list before starting. It stops if no list was supplied,
the registry is empty, a name is unresolved, options conflict, a check is still
running, or a removal candidate is busy or has a missing or invalid receipt.
Mason v2 completes removals asynchronously. Check `:messages` for the outcome.

### Headless provisioning

Load your normal configuration and wait for all checks to finish.

```sh
nvim --headless '+MasonToolsInstallSync' '+qa'
```

A failed sync command exits with status 1 when Neovim was started with
`--headless` and has no attached UI. A successful command continues to `+qa`.
For a provisioning-only config, set `run_on_start = false`. Lua callers can
handle the result themselves with `check_install(false, true)`.

## Configuration

| Setting | Default | Meaning |
| --- | --- | --- |
| `ensure_installed` | `{}` | List of package names or tables with a name at index 1. |
| `auto_update` | `false` | Check for newer releases during startup checks. |
| `run_on_start` | `true` | Schedule a check on startup or when the plugin loads after `VimEnter`. |
| `start_delay` | `0` | Milliseconds to wait before the startup check. |
| `debounce_hours` | unset | Minimum hours between startup attempts. Manual commands bypass this delay. |
| `sync_timeout` | `600000` | Maximum wait in milliseconds for a synchronous run, including registry refresh. |
| `integrations` | all enabled | Accept aliases from the optional plugins below. |

A tool's `auto_update` overrides the global value at startup. Manual Install and
Update commands override both values. Exact pins and range limits always apply.

### Versions and conditions

- `version = 'v1.64.8'` selects an exact Mason tag, including any `v` prefix.
  Even a short tag such as `'1.2'` stays exact.
- `version = '^2.0.0'`, `'~1.2.0'`, `'>=1.5.0'` and `'1.x'` are explicit
  ranges. Use `version_range = '1.2'` to allow any stable 1.2 patch. Supply
  only one version field. Install keeps a matching release. Update asks Mason
  for available tags and selects the highest stable match. If the provider
  cannot list versions, use an exact tag.
- `condition` accepts a boolean or a function returning a boolean. A false
  result skips the entry before registry refresh.
- Use `install_condition = function(name) return vim.fn.executable('npm') == 1 end`
  for installation prerequisites. The installer passes the canonical package
  name only when an install or update is needed after refresh and version
  resolution. A false result skips the job successfully without a start event.
  Exceptions and non-boolean results fail the job. Compatible duplicates share
  each distinct callback once, in declaration order, stopping at the first
  veto. Cleanup and health checks never invoke these callbacks. Clients that
  support older checkouts can test `require('mason-tool-installer').supports_install_condition`.
- `system = true` skips the entry when an executable with the declared name
  exists on `PATH` outside Mason. Use `system = 'lua-language-server'` to check
  a specific executable. This setting leaves existing installs and PATH order
  unchanged.
- Mason receives `target`, `debug`, `force`, `strict` and, on v2, `location`.
  If installing at a custom location could remove an existing global copy,
  the installer preserves the global copy and reports the conflict.

### Names and duplicates

An exact Mason name always wins. For example, `solidity` and `solidity-ls`
refer to different packages. For other names, the installer checks enabled
integrations in order and uses the first match in the registry.

1. [mason-lspconfig](https://github.com/mason-org/mason-lspconfig.nvim)
2. [mason-null-ls](https://github.com/jay-babu/mason-null-ls.nvim)
3. [mason-nvim-dap](https://github.com/jay-babu/mason-nvim-dap.nvim)

Use `integrations = { ['mason-lspconfig'] = false }` to disable one.
Compatible entries for the same package and location share one install. A
plain name and a pin use the pin. Conflicting explicit options skip that
package and report an error while other packages proceed.

## Lua API and events

Use `register()` when separate plugins contribute tools. It appends entries
for the next check. Calling `setup()` again keeps omitted settings and replaces
the list if you supply `ensure_installed`. A running check keeps its snapshot.

```lua
local installer = require('mason-tool-installer')
installer.register { 'shfmt', { 'prettier', system = true } }
local ok = installer.check_install(false, true) -- Install, wait for a boolean result
local preview = installer.clean { dry_run = true } -- sorted names or nil on error
```

The `User` event `MasonToolsStartingInstall` fires once before the first install
in a run. `MasonToolsUpdateCompleted` fires once per check, including a no-op
or failure. Its `data` contains only the names successfully installed or
updated during that run. An empty list alone cannot tell you whether a check
succeeded.

```lua
vim.api.nvim_create_autocmd('User', {
  pattern = 'MasonToolsUpdateCompleted',
  callback = function(event)
    print(vim.inspect(event.data))
  end,
})
```

## Troubleshooting

- **Unknown name or stale registry** — Run `:MasonUpdate`, then
  `:checkhealth mason-tool-installer`. Prefer the package name from `:Mason`
  if an alias plugin is missing.
- **No startup install** — Check `run_on_start`, `start_delay`, `debounce_hours`,
  `condition`, `system` and `install_condition`. A manual Install bypasses startup timing.
- **Version lookup or build failed** — Check `:MasonLog`, the provider's tags
  and `:checkhealth mason`. A sync timeout ends the wait. Mason may still be
  finishing an installation it already started.

## Development

The [commands](plugin/mason-tool-installer.lua) call the [Lua API](lua/mason-tool-installer/init.lua).
[Configuration](lua/mason-tool-installer/config.lua) and [startup](lua/mason-tool-installer/startup.lua)
feed the [installer](lua/mason-tool-installer/installer.lua), which
[resolves names and duplicates](lua/mason-tool-installer/resolve.lua) before
calling the [Mason v1 and v2 adapter](lua/mason-tool-installer/mason.lua).

Run the [regression suite](tests/installer.lua) from the repository root with
Neovim 0.12.0 or 0.13.0 and a checkout of Mason v1.11.0 or v2.3.1.

```sh
MASON_TEST_PATH=/path/to/mason.nvim nvim --headless -u NONE -i NONE \
  --cmd 'lua vim.opt.runtimepath:append(vim.env.MASON_TEST_PATH)' -l tests/installer.lua
```

Each case runs in its own Neovim process with an [offline registry](tests/fixture.lua)
and temporary installation directory. The suite exercises real Mason installs
and checks the exit codes of both sync commands.
