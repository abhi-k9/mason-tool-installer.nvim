-- Neovim sources plugin/ files on load. Register the commands and startup hook once,
-- even if a plugin manager sources this file again.
if vim.g.loaded_mason_tool_installer then
  return
end
assert(vim.fn.has 'nvim-0.12' == 1, 'mason-tool-installer.nvim requires Neovim 0.12 or newer')
vim.g.loaded_mason_tool_installer = true

local function on_start()
  require('mason-tool-installer').run_on_start()
end

if vim.v.vim_did_enter == 1 then
  -- A lazy load after VimEnter missed the event. Let the plugin manager finish setup first.
  vim.schedule(on_start)
else
  vim.api.nvim_create_autocmd('VimEnter', { once = true, callback = on_start })
end

-- Only explicit headless sync commands own the exit status. Lua callers can
-- inspect the boolean result and decide how to handle a failed run.
local function check(update, sync)
  local ok, success = pcall(require('mason-tool-installer').check_install, update, sync)
  if not ok then
    vim.notify(tostring(success), vim.log.levels.ERROR, { title = 'mason-tool-installer' })
  end
  if
    sync
    and (not ok or not success)
    and vim.tbl_contains(vim.v.argv, '--headless')
    and #vim.api.nvim_list_uis() == 0
  then
    vim.cmd 'cquit 1'
  end
end

vim.api.nvim_create_user_command('MasonToolsUpdate', function()
  check(true, false)
end, { desc = 'Install missing tools and update installed tools' })
vim.api.nvim_create_user_command('MasonToolsUpdateSync', function()
  check(true, true)
end, { desc = 'Update tools and wait for completion' })
vim.api.nvim_create_user_command('MasonToolsInstall', function()
  check(false, false)
end, { desc = 'Install missing tools and enforce versions' })
vim.api.nvim_create_user_command('MasonToolsInstallSync', function()
  check(false, true)
end, { desc = 'Install tools and wait for completion' })
vim.api.nvim_create_user_command('MasonToolsClean', function(command)
  if command.args ~= '' and command.args ~= '--dry-run' then
    error 'Usage: MasonToolsClean [--dry-run]'
  end
  require('mason-tool-installer').clean { dry_run = command.args == '--dry-run' }
end, {
  desc = 'Remove unlisted Mason packages or preview with --dry-run',
  nargs = '?',
  complete = function()
    return { '--dry-run' }
  end,
})
