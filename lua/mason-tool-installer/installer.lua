local config = require 'mason-tool-installer.config'
local mason = require 'mason-tool-installer.mason'
local registry = require 'mason-registry'
local resolve = require 'mason-tool-installer.resolve'

local M = {}
local running = 0

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = 'mason-tool-installer' })
end

local function report(message)
  notify(tostring(message), vim.log.levels.ERROR)
end

-- An explicit command overrides both the per-tool and global startup policy.
local function should_update(command, job, settings)
  if command ~= nil then
    return command
  end
  if job.auto_update ~= nil then
    return job.auto_update
  end
  return settings.auto_update
end

---@param force_update? boolean true for Update, false for Install, nil for startup policy
---@param sync? boolean Wait for this run's registry and package callbacks
---@return boolean? success Only synchronous callers receive a result
function M.check_install(force_update, sync)
  local settings = config.current
  local installed = {}
  local done, started, failed = false, false, false
  running = running + 1

  local function fail(message)
    failed = true
    report(message)
  end

  local function complete()
    done = true
    running = running - 1
    if force_update ~= nil and not started and not failed then
      notify 'No tools were installed or updated.'
    end
    vim.api.nvim_exec_autocmds('User', { pattern = 'MasonToolsUpdateCompleted', data = installed })
  end

  local function start(name, version)
    assert(not done, 'Installer run has ended')
    if not started then
      started = true
      vim.api.nvim_exec_autocmds('User', { pattern = 'MasonToolsStartingInstall' })
    end
    notify(version and ('%s: installing %s'):format(name, version) or name .. ': installing')
  end

  local active = resolve.active(settings.ensure_installed, fail)
  local function run(ok, err)
    if done then
      return
    end
    if ok == false then
      fail('Registry refresh failed: ' .. vim.inspect(err))
    end
    -- A failed refresh can still leave a usable local registry.
    local planned, jobs = pcall(function()
      return resolve.plan(active, settings.integrations, mason.registered(), fail)
    end)
    if not planned then
      fail(jobs)
      return complete()
    end
    -- Count only the finalized jobs. The caller can reconfigure or register
    -- more tools without changing the number of callbacks this run needs.
    local remaining = #jobs
    if remaining == 0 then
      return complete()
    end
    for _, job in ipairs(jobs) do
      mason.install(job, should_update(force_update, job, settings), start, function(success, changed)
        if done then
          return
        end
        if not success then
          fail(job.name .. ': ' .. tostring(changed))
        elseif changed then
          table.insert(installed, job.name)
          notify(job.name .. ': successfully installed')
        end
        remaining = remaining - 1
        if remaining == 0 then
          complete()
        end
      end)
    end
  end

  if #active == 0 then
    complete()
  else
    local ok, err = pcall(registry.refresh, vim.schedule_wrap(run))
    if not ok then
      fail(err)
      complete()
    end
  end
  if sync then
    if not done then
      local finished, reason = vim.wait(settings.sync_timeout, function()
        return done
      end)
      if not finished then
        -- Ignore late callbacks and release the run even if the registry never replies.
        -- Mason still owns any install handles it already started.
        fail(reason == -2 and 'Interrupted while waiting for Mason' or 'Timed out waiting for Mason')
        complete()
      end
    end
    return not failed
  end
end

local function plan_removals()
  assert(config.has_list, 'Configure ensure_installed before cleaning')
  assert(running == 0, 'Wait for pending installer checks before cleaning')
  local settings = config.current
  local known = mason.registered()
  assert(next(known), 'No cached Mason packages. Run :MasonUpdate before cleaning.')
  local expected = {}
  -- Cleaning must protect skipped entries too. Any unresolved name or conflict
  -- aborts the entire plan, including when an optional integration is missing.
  local jobs = resolve.plan(settings.ensure_installed, settings.integrations, known, error)
  for _, job in ipairs(jobs) do
    expected[job.name] = true
  end
  return mason.removals(known, expected)
end

---@param opts? {dry_run?:boolean}
---@return string[]? packages Planned removals, or nil if preflight failed
function M.clean(opts)
  if opts ~= nil then
    vim.validate('clean options', opts, 'table')
    for key, value in pairs(opts) do
      assert(key == 'dry_run', 'Unknown cleanup option ' .. tostring(key))
      vim.validate('dry_run', value, 'boolean')
    end
  end
  local ok, packages = pcall(plan_removals)
  if not ok then
    report('Cleanup aborted: ' .. tostring(packages))
    return
  end
  local names = vim.tbl_map(function(pkg)
    return pkg.name
  end, packages)
  if #names == 0 then
    notify 'No tools to remove.'
  elseif opts and opts.dry_run then
    notify('Would uninstall: ' .. table.concat(names, ', '))
  else
    for _, pkg in ipairs(packages) do
      local function finished(success, err)
        if success then
          notify('Uninstalled ' .. pkg.name)
        else
          report(pkg.name .. ': failed to uninstall: ' .. tostring(err))
        end
      end
      local launched, err = pcall(mason.uninstall, pkg, finished)
      if not launched then
        finished(false, err)
      end
    end
  end
  return names
end

return M
