# mason-tool-installer.nvim

Declare the tools you want Mason to install, pin versions, and update them on
startup or from a Neovim command. This fork is maintained at
[abhi-k9/mason-tool-installer.nvim](https://github.com/abhi-k9/mason-tool-installer.nvim).

## Installation

Install [mason.nvim](https://github.com/mason-org/mason.nvim) and call its
`setup()` before configuring the installer. Use a Neovim version supported by
your Mason release. The installer supports Mason v1 and v2.

With lazy.nvim, this spec installs StyLua and ShellCheck on first startup:

```lua
{
  'abhi-k9/mason-tool-installer.nvim',
  dependencies = { { 'mason-org/mason.nvim', opts = {} } },
  opts = { ensure_installed = { 'stylua', 'shellcheck' } },
}
```

With vim-plug, add both plugins and run `:PlugInstall`:

```vim
Plug 'mason-org/mason.nvim'
Plug 'abhi-k9/mason-tool-installer.nvim'
```

Then call `require('mason').setup()` and configure the installer as shown below.

## Configuration

Use the package names shown by `:Mason`. Each entry is a name or a table with
the name at index 1. A table can also carry Mason install options such as
`version`, `target`, `debug`, `force`, `strict`, and, on Mason v2, `location`.

```lua
require('mason-tool-installer').setup {
  ensure_installed = {
    'stylua',
    { 'golangci-lint', version = 'v1.64.8' },
    { 'bash-language-server', auto_update = true },
    { 'gopls', condition = function() return vim.fn.executable('go') == 1 end },
    -- Keep using a system-provided clang-format if one is available.
    { 'clang-format', condition = function() return vim.fn.executable('clang-format') == 0 end },
  },
}
```

A version pin applies to both install and update commands. Use an exact version
supported by the Mason package. A false condition skips the entry for that run.
Mason adds its bin directory to PATH, so an executable check also sees tools
already installed by Mason.

| Option | Default | Behavior |
| --- | --- | --- |
| `ensure_installed` | `{}` | Tools to manage. |
| `auto_update` | `false` | Update unpinned tools during startup checks. A per-tool boolean overrides this setting. |
| `run_on_start` | `true` | Run once at startup, or after the plugin loads if Neovim has already started. |
| `start_delay` | `0` | Milliseconds to wait before the startup check. |
| `debounce_hours` | unset | Minimum hours between startup attempts. Manual commands always run. |
| `integrations` | all enabled | Accept aliases from the installed integrations below. |

The debounce timestamp lives at `stdpath('state')/mason-tool-installer-debounce`
on Neovim 0.8 and later. An existing timestamp in `stdpath('data')` is honored
during migration. Older Neovim versions use the data directory.

Optional integrations accept alternate names from
[mason-lspconfig](https://github.com/mason-org/mason-lspconfig.nvim),
[mason-null-ls](https://github.com/jay-babu/mason-null-ls.nvim), and
[mason-nvim-dap](https://github.com/jay-babu/mason-nvim-dap.nvim).
Set an integration to `false` to keep this plugin from loading its module:

```lua
require('mason-tool-installer').setup {
  ensure_installed = { 'lua-language-server' },
  integrations = { ['mason-lspconfig'] = false },
}
```

On Mason v2, if a tool is installed globally and a custom `location` needs an
install or update, the installer reports the conflict and preserves the global
copy. Mason v2 can remove that copy when promoting an install to another location.

## Commands

| Command | Behavior |
| --- | --- |
| `:MasonToolsInstall` | Install missing tools and correct mismatched pins. |
| `:MasonToolsUpdate` | Also update unpinned tools to the latest registry version. |
| `:MasonToolsInstallSync` | Run the install command and wait for completion. |
| `:MasonToolsUpdateSync` | Run the update command and wait for completion. |
| `:MasonToolsClean` | Uninstall registered packages in Mason's global installation that are absent from the configured list. |

Clean keeps all listed tools, including entries whose condition currently
returns false. **An empty list makes every registered, globally installed tool
eligible for removal.**

For headless provisioning, load your usual Neovim configuration and run:

```sh
nvim --headless '+MasonToolsInstallSync' '+qa'
```

Use `:messages` for the result of individual installs and `:MasonLog` for Mason's
installation log. A sync command waits for completion even when a package fails.

## Events

`MasonToolsStartingInstall` fires once when a run starts its first install.
`MasonToolsUpdateCompleted` fires once when the check finishes, including for
an empty list or an already up-to-date setup. On Neovim 0.8 and later its
`data` field lists the packages this run successfully installed or updated.

```lua
vim.api.nvim_create_autocmd('User', {
  pattern = 'MasonToolsUpdateCompleted',
  callback = function(event)
    print(vim.inspect(event.data))
  end,
})
```

## Developing the plugin

To trace an install from the command line to its completion event, follow these
three files in order.

1. Find `:MasonToolsInstallSync` in the plugin entry point. Its two arguments to
   `check_install` select the update policy and whether to wait. The startup
   hook in the same file calls `run_on_start`. [Plugin entry point](plugin/mason-tool-installer.lua)
2. Follow `check_install` into `check_entry` for option handling and alias
   resolution, then into `ensure_package` for version checks and installation.
   Each entry calls `finish` for an install, skip or error. The last entry
   triggers the completion event. [Installer module](lua/mason-tool-installer/init.lua)
3. Find the matching command in the regression suite. It runs real Mason
   installs against a small in-memory registry and captures the same messages
   and events a user would see. [Installer tests](tests/installer.lua)

### Running the tests

From the root of this fork, use Git and Neovim 0.11.5 to run the suite against
both Mason APIs. The following shell commands use a temporary Mason checkout.
Each Neovim process loads one release and installs its test packages in a fresh
temporary directory.

```sh
(
  set -e
  mason_dir=$(mktemp -d)
  git clone --quiet https://github.com/mason-org/mason.nvim.git "$mason_dir"
  for version in v1.11.0 v2.3.1; do
    git -C "$mason_dir" checkout --quiet "$version"
    MASON_TEST_PATH="$mason_dir" nvim --headless -u NONE -i NONE \
      --cmd 'lua vim.opt.runtimepath:append(vim.env.MASON_TEST_PATH)' -l tests/installer.lua
  done
)
```

Each successful run prints `Installer regression checks passed on` followed by
the Mason version. A failed assertion exits with a nonzero status.
