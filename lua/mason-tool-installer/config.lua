---@class MasonToolOptions : PackageInstallOpts
---@field [1] string Mason package name or integration alias
---@field version? string Exact tag or an explicit Neovim range such as ^1.2.0
---@field version_range? string Range including partial versions such as 1.2
---@field auto_update? boolean Override the startup update policy
---@field condition? boolean|fun():boolean
---@field install_condition? fun(name:string):boolean Check prerequisites only for pending installs
---@field system? boolean|string Skip when this executable exists outside Mason

---@alias MasonToolEntry string|MasonToolOptions
---@class MasonToolInstallerSettings
---@field ensure_installed? MasonToolEntry[]
---@field auto_update? boolean
---@field run_on_start? boolean
---@field start_delay? integer Startup delay in milliseconds
---@field sync_timeout? integer Maximum wait in milliseconds
---@field debounce_hours? number
---@field integrations? MasonToolInstallerIntegrations

---@class MasonToolInstallerIntegrations
---@field ["mason-lspconfig"]? boolean
---@field ["mason-null-ls"]? boolean
---@field ["mason-nvim-dap"]? boolean

local M = {}

M.current = {
  ensure_installed = {},
  auto_update = false,
  run_on_start = true,
  start_delay = 0,
  sync_timeout = 600000,
  integrations = {
    ['mason-lspconfig'] = true,
    ['mason-null-ls'] = true,
    ['mason-nvim-dap'] = true,
  },
}

local option_types = {
  version = 'string',
  version_range = 'string',
  target = 'string',
  debug = 'boolean',
  force = 'boolean',
  strict = 'boolean',
  location = 'table',
  auto_update = 'boolean',
  condition = { 'boolean', 'function' },
  install_condition = 'function',
  system = { 'boolean', 'string' },
}

-- Keep bare tags (including "1.2") exact for existing configurations.
local function is_range(value)
  return value:lower() == 'x' or value:find '^[~^<>=*]' or value:find '%.[xX*]$' or value:find(' - ', 1, true)
end

-- vim.version.range() coerces text around a version. Reject compound or
-- malformed constraints instead of silently installing outside the user's range.
local function valid_bound(value)
  return value:match '^v?%d+$' or value:match '^v?%d+%.%d+$' or value:match '^v?%d+%.%d+%.%d+$'
end

local function validate_range(spec)
  if spec == '*' then
    return true
  end
  local left, right = spec:match '^(%S+) %- (%S+)$'
  if left then
    if not valid_bound(left) or not valid_bound(right) then
      return false
    end
  else
    local value = spec:match '^[<>]=?(.+)$' or spec:match '^[=~^](.+)$' or spec
    if not valid_bound(value) and not value:match '^v?%d+%.[x*]$' and not value:match '^v?%d+%.%d+%.[x*]$' then
      return false
    end
  end
  local range = vim.version.range(spec)
  return range and range.from and (not range.to or range.from <= range.to)
end

local function entry_for(item, index)
  local key = ('ensure_installed[%d]'):format(index)
  if type(item) == 'string' then
    item = { item }
  end
  vim.validate(key, item, 'table')
  vim.validate(key .. '[1]', item[1], 'string')
  assert(item[1]:find '%S', key .. ' needs a package name')
  for field, value in pairs(item) do
    if field ~= 1 then
      local label = key .. '.' .. tostring(field)
      local expected = assert(option_types[field], 'Unknown option ' .. label)
      vim.validate(label, value, expected)
      assert(type(value) ~= 'string' or value:find '%S', label .. ' cannot be empty')
    end
  end

  local version, spec = item.version, item.version_range
  assert(not (version and spec), key .. ' cannot specify both version and version_range')
  if version and is_range(version) then
    spec, version = version, nil
  end
  if spec then
    spec = spec:lower():gsub('^x$', '*')
    assert(validate_range(spec), key .. ' has an invalid version range')
  end
  if item.location then
    assert(require('mason.version').MAJOR_VERSION == 2, key .. '.location requires Mason v2')
    vim.validate(key .. '.location.get_dir', item.location.get_dir, 'function')
    vim.validate(key .. '.location.package', item.location.package, 'function')
    vim.validate(key .. '.location.bin', item.location.bin, 'function')
  end

  -- Copy the caller's values once. Keep Mason's InstallLocation object and its metatable.
  return {
    name = item[1],
    condition = item.condition,
    install_condition = item.install_condition,
    system = item.system,
    auto_update = item.auto_update,
    version_range = spec,
    opts = {
      version = version,
      target = item.target,
      debug = item.debug,
      force = item.force,
      strict = item.strict,
      location = item.location,
    },
  }
end

local function append(entries, tools)
  vim.validate('ensure_installed', tools, vim.islist, 'a list of tools')
  for _, item in ipairs(tools) do
    entries[#entries + 1] = entry_for(item, #entries + 1)
  end
end

-- Each published configuration owns its list. Pending refreshes keep their original snapshot.
---@param settings? MasonToolInstallerSettings
function M.setup(settings)
  vim.validate('settings', settings, 'table', true)
  settings = settings or {}
  local config = vim.tbl_deep_extend('force', M.current, settings)
  vim.validate('auto_update', config.auto_update, 'boolean')
  vim.validate('run_on_start', config.run_on_start, 'boolean')
  vim.validate('start_delay', config.start_delay, 'number')
  vim.validate('sync_timeout', config.sync_timeout, 'number')
  vim.validate('debounce_hours', config.debounce_hours, 'number', true)
  assert(config.start_delay >= 0 and config.start_delay % 1 == 0, 'start_delay must be a non-negative integer')
  assert(config.sync_timeout > 0 and config.sync_timeout % 1 == 0, 'sync_timeout must be a positive integer')
  if config.debounce_hours then
    assert(
      config.debounce_hours >= 0 and config.debounce_hours < math.huge,
      'debounce_hours must be finite and non-negative'
    )
  end
  vim.validate('integrations', config.integrations, 'table')
  for _, name in ipairs { 'mason-lspconfig', 'mason-null-ls', 'mason-nvim-dap' } do
    vim.validate(name, config.integrations[name], 'boolean', true)
  end
  if settings.ensure_installed ~= nil then
    config.ensure_installed = {}
    append(config.ensure_installed, settings.ensure_installed)
    M.has_list = true
  end
  M.current = config
end

---@param tools MasonToolEntry[]
function M.register(tools)
  local entries = vim.list_extend({}, M.current.ensure_installed)
  append(entries, tools)
  if #entries == #M.current.ensure_installed then
    return
  end
  M.current = vim.tbl_extend('force', M.current, { ensure_installed = entries })
  M.has_list = true
end

return M
