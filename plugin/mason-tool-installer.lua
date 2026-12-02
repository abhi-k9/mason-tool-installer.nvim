if vim.g.loaded_mason_tool_installer then
  return
end
vim.g.loaded_mason_tool_installer = true

local function on_start()
  require('mason-tool-installer').run_on_start()
end

if vim.v.vim_did_enter == 1 then
  -- Let the plugin manager finish setup before reading the startup options.
  vim.schedule(on_start)
else
  vim.api.nvim_create_autocmd('VimEnter', { once = true, callback = on_start })
end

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
