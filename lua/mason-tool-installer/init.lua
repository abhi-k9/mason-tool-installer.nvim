assert(vim.fn.has 'nvim-0.12' == 1, 'mason-tool-installer.nvim requires Neovim 0.12 or newer')

local config = require 'mason-tool-installer.config'
local startup = require 'mason-tool-installer.startup'
local M = { supports_install_condition = true }

---@param settings? MasonToolInstallerSettings
function M.setup(settings)
  config.setup(settings)
  startup.reconfigure()
end

-- Keep setup light. Commands and startup checks load Mason when needed.
---@param force_update? boolean true for Update, false for Install, nil for startup policy
---@param sync? boolean
---@return boolean? success
function M.check_install(force_update, sync)
  return require('mason-tool-installer.installer').check_install(force_update, sync)
end

---@param opts? {dry_run?:boolean}
---@return string[]?
function M.clean(opts)
  return require('mason-tool-installer.installer').clean(opts)
end

M.register = config.register
M.run_on_start = startup.schedule

return M
