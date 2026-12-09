-- Startup checks and the Install and Update commands enter through check_install. Each invocation
-- tracks its own entries while Mason handles the individual package installs.
---@module "mason-registry"
local mr = require 'mason-registry'

local mlsp, mnls, mdap

local IS_V1 = require('mason.version').MAJOR_VERSION == 1

---@class MasonToolOptions : PackageInstallOpts
---@field [1] string Mason package name or integration alias
---@field auto_update? boolean Override the startup update policy
---@field condition? fun(): boolean Check this entry only when true
---@alias MasonToolEntry string | MasonToolOptions

---@class MasonToolInstallerSettings
---@field ensure_installed MasonToolEntry[] List of tools to install
---@field auto_update? boolean Auto-update installed tools
---@field run_on_start? boolean Run installation check on start
---@field start_delay? number Delay in ms before running on start
---@field debounce_hours? number Hours to wait before re-running
---@field integrations? MasonToolInstallerIntegrations Integration settings

---@class MasonToolInstallerIntegrations
---@field ["mason-lspconfig"]? boolean Enable mason-lspconfig integration
---@field ["mason-null-ls"]? boolean Enable mason-null-ls integration
---@field ["mason-nvim-dap"]? boolean Enable mason-nvim-dap integration

---@type MasonToolInstallerSettings
local SETTINGS = {
  ensure_installed = {},
  auto_update = false,
  run_on_start = true,
  start_delay = 0,
  debounce_hours = nil,
  integrations = {
    ['mason-lspconfig'] = true,
    ['mason-null-ls'] = true,
    ['mason-nvim-dap'] = true,
  },
}

local setup_integrations = function()
  -- setup() can be called again with an integration disabled. Drop the old
  -- module references, then load whichever optional plugins are enabled and available.
  mlsp, mnls, mdap = nil, nil, nil
  if SETTINGS.integrations['mason-lspconfig'] then
    local ok_mlsp, mlsp_mod = pcall(require, 'mason-lspconfig')
    if ok_mlsp then
      ---@module "mason-lspconfig"
      mlsp = mlsp_mod
    end
  end

  if SETTINGS.integrations['mason-null-ls'] then
    local ok_mnls, mnls_mod = pcall(require, 'mason-null-ls.mappings.source')
    if ok_mnls then
      ---@module "mason-null-ls.mappings.source"
      mnls = mnls_mod
    end
  end

  if SETTINGS.integrations['mason-nvim-dap'] then
    local ok_mdap, mdap_mod = pcall(require, 'mason-nvim-dap.mappings.source')
    if ok_mdap then
      ---@module "mason-nvim-dap.mappings.source"
      mdap = mdap_mod
    end
  end
end

-- Merge into the current settings so a later setup() can override individual options.
---@param settings? MasonToolInstallerSettings
local setup = function(settings)
  local config = vim.tbl_deep_extend('force', SETTINGS, settings or {})
  ---@type {}
  local validators = {
    ensure_installed = { config.ensure_installed, 'table', true },
    auto_update = { config.auto_update, 'boolean', true },
    run_on_start = { config.run_on_start, 'boolean', true },
    start_delay = { config.start_delay, 'number', true },
    debounce_hours = { config.debounce_hours, 'number', true },
    integrations = { config.integrations, 'table', true },
    ['mason-lspconfig'] = { config.integrations['mason-lspconfig'], 'boolean', true },
    ['mason-null-ls'] = { config.integrations['mason-null-ls'], 'boolean', true },
    ['mason-nvim-dap'] = { config.integrations['mason-nvim-dap'], 'boolean', true },
  }
  -- Neovim 0.11 introduced the per-field form of vim.validate.
  if vim.fn.has 'nvim-0.11.0' == 1 then
    for key, value in pairs(validators) do
      vim.validate(key, value[1], value[2], value[3])
    end
  else
    vim.validate(validators)
  end
  for _, entry in pairs(config.ensure_installed) do
    local name = type(entry) == 'table' and entry[1] or entry
    assert(type(name) == 'string' and name ~= '', 'ensure_installed entries must contain a package name')
  end
  SETTINGS = config
  setup_integrations()
end

local function read_timestamp(path)
  local file = io.open(path)
  if file then
    local last = tonumber(file:read '*l')
    file:close()
    return last
  end
end

local function can_run(hours)
  local dir = vim.fn.stdpath(vim.fn.has 'nvim-0.8' == 1 and 'state' or 'data')
  local filename = '/mason-tool-installer-debounce'
  -- Honor a stamp from the old data directory until the next startup check writes a new one.
  local last = read_timestamp(dir .. filename) or read_timestamp(vim.fn.stdpath 'data' .. filename)
  local now = os.time()
  -- A clock adjustment can leave the stamp in the future. Start a fresh interval in that case.
  if last and now >= last and now - last < hours * 3600 then
    return false
  end

  -- The timestamp is best effort. An inaccessible state directory should not prevent a check.
  pcall(vim.fn.mkdir, dir, 'p')
  local file = io.open(dir .. filename, 'w')
  if file then
    file:write(tostring(now))
    file:close()
  end
  return true
end

-- Resolve integration aliases to registry names for both installation and cleanup.
-- Cache the LSP lookup table for this run so later runs can pick up mapping changes.
local function name_mapper()
  local lsp_names
  return function(name)
    if mlsp then
      if not lsp_names then
        local mappings = mlsp.get_mappings()
        -- The field name depends on the mason-lspconfig release.
        lsp_names = mappings.lspconfig_to_package or mappings.lspconfig_to_mason
      end
      name = lsp_names[name] or name
    end
    if mnls then
      name = mnls.getPackageFromNullLs(name) or name
    end
    if mdap then
      name = mdap.nvim_dap_to_package[name] or name
    end
    return name
  end
end

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = 'mason-tool-installer' })
end

-- Only these per-tool fields are passed to Mason. The installer consumes condition and auto_update itself.
local option_keys = { 'version', 'debug', 'target', 'force', 'strict', 'location' }

-- Present one completion callback to the caller. Mason v2 takes it directly.
-- On v1, detach the unused event listener so a later install cannot complete this one again.
local function install(pkg, opts, callback)
  if not IS_V1 then
    pkg:install(opts, callback)
    return
  end
  local success, failure
  success = function()
    pkg:off('install:failed', failure)
    callback(true)
  end
  failure = function(handle)
    pkg:off('install:success', success)
    local stderr = handle.stdio.buffers.stderr
    local last_line = table.concat(stderr):match '([^\r\n]+)[\r\n]*$'
    callback(false, last_line or 'see :MasonLog')
  end
  pkg:once('install:success', success)
  pkg:once('install:failed', failure)
  local ok, err = pcall(pkg.install, pkg, opts)
  if not ok then
    pkg:off('install:success', success)
    pkg:off('install:failed', failure)
    error(err)
  end
end

-- Report the install decision through decide(needed, version, err) so callers
-- can handle both v1's callbacks and v2's immediate version lookups.
-- Pins apply on every run. Only unpinned, already-installed tools use the update policy.
local function check_version(pkg, opts, update, decide)
  if not pkg:is_installed(opts.location) then
    return decide(true)
  end
  if not opts.version and not update then
    return decide(false)
  end
  if not IS_V1 then
    local desired = opts.version or pkg:get_latest_version()
    return decide(pkg:get_installed_version(opts.location) ~= desired, desired)
  end
  if opts.version then
    pkg:get_installed_version(function(ok, current)
      decide(ok and current ~= opts.version, opts.version, not ok and current or nil)
    end)
  else
    pkg:check_new_version(function(ok, info)
      -- v1 also returns false when the package is already current.
      decide(ok, ok and info.latest_version or nil)
    end)
  end
end

local function ensure_package(pkg, opts, update, start, finish)
  -- A version or handle callback can run after check_entry returns. Route errors
  -- back to this entry's finish callback so the run can still reach completion.
  local function guarded(fn)
    return function(...)
      local ok, err = pcall(fn, ...)
      if not ok then
        finish(nil, pkg.name .. ': ' .. tostring(err))
      end
    end
  end

  local check
  local function wait_for_install()
    local handle = IS_V1 and pkg:get_handle() or pkg:get_install_handle()
    local active = handle:or_else(nil)
    if active and not active:is_closed() then
      active:once('closed', vim.schedule_wrap(check))
      return true
    end
  end

  local function decide(needed, version, err)
    if err then
      return finish(nil, pkg.name .. ': ' .. tostring(err))
    end
    if not needed then
      return finish()
    end
    -- v1 version checks can yield while another caller starts an installation.
    if IS_V1 and wait_for_install() then
      return
    end
    -- Mason v2 promotes a staged install by uninstalling the global copy, even for a custom destination.
    if not IS_V1 and opts.location and pkg:is_installed() then
      local global = require('mason-core.installer.InstallLocation').global()
      if opts.location:get_dir() ~= global:get_dir() then
        return finish(nil, pkg.name .. ': installing at this location would remove the global Mason installation')
      end
    end
    opts.version = version or opts.version
    start()
    notify(opts.version and ('%s: installing %s'):format(pkg.name, opts.version) or pkg.name .. ': installing')
    install(
      pkg,
      opts,
      vim.schedule_wrap(function(ok, reason)
        if ok then
          finish(pkg.name)
        else
          finish(nil, ('%s: failed to install (%s)'):format(pkg.name, tostring(reason)))
        end
      end)
    )
  end

  -- Another entry, command, or Mason itself may already be installing this package.
  -- Recheck the receipt after it finishes, including the requested location and pin.
  check = guarded(function()
    if not wait_for_install() then
      check_version(pkg, opts, update, guarded(decide))
    end
  end)
  check()
end

---@param force_update? boolean true for Update, false for Install, nil for startup policy
---@param sync? boolean Wait for this run's registry and package callbacks
local function check_install(force_update, sync)
  local settings = SETTINGS
  local entries = settings.ensure_installed
  local remaining = vim.tbl_count(entries)
  local installed, started, failed, done = {}, false, false, false
  local map_name = name_mapper()

  local function complete()
    done = true
    if force_update ~= nil and not started and not failed then
      notify 'No tools were installed or updated.'
    end
    local event = { pattern = 'MasonToolsUpdateCompleted' }
    if vim.fn.has 'nvim-0.8' == 1 then
      event.data = installed
    end
    vim.api.nvim_exec_autocmds('User', event)
  end

  local function start()
    if not started then
      started = true
      vim.api.nvim_exec_autocmds('User', { pattern = 'MasonToolsStartingInstall' })
    end
  end

  -- Each configured entry consumes one count, including duplicates and skips.
  -- Only a successful install supplies a name for this run's completion event.
  local function finish(name, err)
    if err then
      failed = true
      notify(tostring(err), vim.log.levels.ERROR)
    elseif name then
      table.insert(installed, name)
      notify(name .. ': successfully installed')
    end
    remaining = remaining - 1
    if remaining == 0 then
      complete()
    end
  end

  local function check_entry(item)
    local name, opts, update = item, {}, settings.auto_update
    if type(item) == 'table' then
      name = item[1]
      if item.condition and not item.condition() then
        return finish()
      end
      if item.auto_update ~= nil then
        update = item.auto_update
      end
      for _, key in ipairs(option_keys) do
        opts[key] = item[key]
      end
    end
    -- An explicit Install or Update command overrides both startup update settings.
    if force_update ~= nil then
      update = force_update
    end

    local pkg = mr.get_package(map_name(name))
    ensure_package(pkg, opts, update, start, finish)
  end

  local function run(ok, err)
    if ok == false then
      failed = true
      notify('Registry refresh failed: ' .. vim.inspect(err), vim.log.levels.ERROR)
    end
    -- A failed refresh can still leave a usable local registry.
    for _, item in pairs(entries) do
      local checked, message = pcall(check_entry, item)
      if not checked then
        finish(nil, message)
      end
    end
  end

  if remaining == 0 then
    complete()
  elseif mr.refresh then
    mr.refresh(vim.schedule_wrap(run))
  else
    vim.schedule(run)
  end
  -- vim.wait processes events so scheduled callbacks can finish this run. A timeout
  -- starts another wait interval, while a user interrupt releases the waiting command.
  if sync then
    while not done do
      local _, reason = vim.wait(10000, function()
        return done
      end)
      if reason == -2 then
        break
      end
    end
  end
end

local function run_on_start()
  -- Apply the debounce when the delay expires. Manual commands enter check_install directly.
  if SETTINGS.run_on_start then
    vim.defer_fn(function()
      if SETTINGS.debounce_hours == nil or can_run(SETTINGS.debounce_hours) then
        check_install()
      end
    end, SETTINGS.start_delay)
  end
end

local function clean()
  local expected = {}
  local map_name = name_mapper()
  -- A condition can skip an install for this session. Its package is still part of the user's list.
  for _, item in pairs(SETTINGS.ensure_installed) do
    expected[map_name(type(item) == 'table' and item[1] or item)] = true
  end
  for _, name in ipairs(mr.get_installed_package_names()) do
    -- An old installation can outlive its registry entry.
    if not expected[name] then
      local ok, pkg = pcall(mr.get_package, name)
      if ok then
        notify('Uninstalling ' .. name)
        pkg:uninstall()
      end
    end
  end
end

return {
  run_on_start = run_on_start,
  check_install = check_install,
  setup = setup,
  clean = clean,
}
