local M = {}

-- Inspect local configuration and cached registry data only. Never run a
-- condition, download a registry or install a package during :checkhealth.
function M.check()
  vim.health.start 'mason-tool-installer.nvim'
  if vim.fn.has 'nvim-0.12' == 0 then
    return vim.health.error 'Neovim 0.12 or newer is required.'
  end
  vim.health.ok('Neovim ' .. tostring(vim.version()))
  local ok, mason = pcall(require, 'mason')
  if not ok or not mason.has_setup then
    return vim.health.error(
      'Mason is unavailable or unconfigured.',
      { "Install mason.nvim and call require('mason').setup()." }
    )
  end
  vim.health.ok('Mason ' .. require('mason.version').VERSION)
  local config = require 'mason-tool-installer.config'
  if not config.has_list then
    vim.health.warn 'No tool list configured. Set ensure_installed or call register().'
  end

  local success, err = pcall(function()
    local known = require('mason-tool-installer.mason').registered()
    if not next(known) then
      return vim.health.warn('No cached registry packages.', { 'Run :MasonUpdate and check :MasonLog.' })
    end
    local settings = config.current
    local jobs = require('mason-tool-installer.resolve').plan(
      settings.ensure_installed,
      settings.integrations,
      known,
      vim.health.error
    )
    vim.health.info(('%d configured entries, %d resolved tools'):format(#settings.ensure_installed, #jobs))
  end)
  if not success then
    vim.health.error(tostring(err), { 'Check :MasonLog and run :MasonUpdate.' })
  end
end

return M
