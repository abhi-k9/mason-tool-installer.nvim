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

-- Update passes true to upgrade unpinned tools. Install passes false to install
-- missing tools and correct pins. The second argument makes Sync wait for completion.
vim.api.nvim_create_user_command('MasonToolsUpdate', function()
  require('mason-tool-installer').check_install(true)
end, { force = true })
vim.api.nvim_create_user_command('MasonToolsUpdateSync', function()
  require('mason-tool-installer').check_install(true, true)
end, { force = true })
vim.api.nvim_create_user_command('MasonToolsInstall', function()
  require('mason-tool-installer').check_install(false)
end, { force = true })
vim.api.nvim_create_user_command('MasonToolsInstallSync', function()
  require('mason-tool-installer').check_install(false, true)
end, { force = true })
vim.api.nvim_create_user_command('MasonToolsClean', function()
  require('mason-tool-installer').clean()
end, { force = true })
