-- Keep Mason's version-specific package, receipt and installer APIs here.
local async = require 'mason-core.async'
local registry = require 'mason-registry'
local v1 = require('mason.version').MAJOR_VERSION == 1
local M = {}

function M.registered()
  local names = {}
  if v1 then
    for _, name in ipairs(registry.get_all_package_names()) do
      names[name] = true
    end
  else
    -- v2 can synthesize a package from an orphaned receipt. Only real registry
    -- sources contribute specs, even after a lookup has cached a synthetic name.
    for _, spec in ipairs(registry.get_all_package_specs()) do
      names[spec.name] = true
    end
  end
  return names
end

local function active_handle(pkg)
  local handle = (v1 and pkg:get_handle() or pkg:get_install_handle()):or_else(nil)
  if handle and not handle:is_closed() then
    return handle
  end
end

local function installed_version(pkg, location)
  if not v1 then
    return pkg:get_installed_version(location)
  end
  local ok, current = async.promisify(pkg.get_installed_version)(pkg)
  async.scheduler()
  if not ok then
    error(current, 0)
  end
  return current
end

-- Mason returns provider tags, possibly unsorted and prefixed with "v".
-- Compare parsed versions but pass the original tag to the installer.
local function semantic(tag)
  if type(tag) == 'string' then
    local version = tag:gsub('^[vV]', ''):gsub('%+[%w.-]+$', '')
    return vim.version.parse(version, { strict = true })
  end
end

local function range_version(pkg, spec, update, location)
  local range = vim.version.range(spec)
  local function matches(version)
    return version and not version.prerelease and range:has(version)
  end
  if not update and pkg:is_installed(location) and matches(semantic(installed_version(pkg, location))) then
    return false
  end
  local result
  if v1 then
    result = require('mason-core.installer.registry').get_versions(pkg.spec)
  else
    result = pkg:get_all_versions()
  end
  async.scheduler()
  if result:is_failure() then
    error(('Cannot list versions for %s (%s). Try an exact tag.'):format(spec, tostring(result:err_or_nil())), 0)
  end
  local versions = result:get_or_throw()
  local best, tag
  for _, candidate in ipairs(versions) do
    local version = semantic(candidate)
    if matches(version) and (not best or version > best) then
      best, tag = version, candidate
    end
  end
  assert(tag, 'No available version matches ' .. spec)
  -- Another job may have finished while the provider fetched its version list.
  return not pkg:is_installed(location) or installed_version(pkg, location) ~= tag, tag
end

-- Returns whether an installation is necessary, and optionally the desired tag.
local function decision(pkg, job, update)
  local opts = job.opts
  if job.version_range then
    return range_version(pkg, job.version_range, update, opts.location)
  end
  if not pkg:is_installed(opts.location) then
    return true, opts.version
  end
  if not opts.version and not update then
    return false
  end
  if opts.version or not v1 then
    local desired = opts.version or pkg:get_latest_version()
    return installed_version(pkg, opts.location) ~= desired, desired
  end

  -- v1 signals "current" and provider errors through the same false callback.
  local ok, info = async.promisify(pkg.check_new_version)(pkg)
  async.scheduler()
  if ok then
    return true, info.latest_version
  end
  local message = tostring(info)
  if message:find('is not outdated.', 1, true) or message:find('is up to date.', 1, true) then
    return false
  end
  error('Version check failed: ' .. message, 0)
end

local function install_v1(pkg, opts, callback)
  local success, failure
  success = function()
    pkg:off('install:failed', failure)
    callback(true)
  end
  failure = function(handle)
    pkg:off('install:success', success)
    -- Scan each byte once. Backtracking from an end anchor can freeze Neovim
    -- when a build emits long stderr lines before the final diagnostic.
    local last_line
    for line in table.concat(handle.stdio.buffers.stderr):gmatch '[^\r\n]+' do
      last_line = line
    end
    callback(false, last_line or 'see :MasonLog')
  end
  pkg:once('install:success', success)
  pkg:once('install:failed', failure)
  local ok, err = pcall(pkg.install, pkg, opts)
  if not ok then
    pkg:off('install:success', success)
    pkg:off('install:failed', failure)
    error(err, 0)
  end
end

-- Each job runs in a Mason coroutine. Waiting on an active handle yields to
-- other packages. Re-read the receipt after any competing install finishes.
local function ensure_package(job, update, start)
  local pkg = registry.get_package(job.name)
  local opts = job.opts
  local needed, version
  repeat
    local handle = active_handle(pkg)
    while handle do
      async.promisify(function(done)
        handle:once('closed', vim.schedule_wrap(done))
      end)()
      handle = active_handle(pkg)
    end
    needed, version = decision(pkg, job, update)
  until not active_handle(pkg)
  if not needed then
    return false
  end

  -- Mason v2's staging promotion can remove a global copy at another location.
  if opts.location and pkg:is_installed() then
    local global = require('mason-core.installer.InstallLocation').global()
    if opts.location:get_dir() ~= global:get_dir() then
      error('installing at this location would remove the global Mason installation', 0)
    end
  end
  -- Only pending work pays for prerequisites. A veto is a successful skip,
  -- so it must precede both the start event and Mason's install handle.
  if job.checks then
    for _, check in ipairs(job.checks) do
      local ready = check(pkg.name)
      vim.validate('install_condition result', ready, 'boolean')
      if not ready then
        return false
      end
    end
  end
  opts.version = version
  start(pkg.name, version)
  local ok, reason = async.promisify(v1 and install_v1 or pkg.install)(pkg, opts)
  if not ok then
    error('failed to install (' .. tostring(reason) .. ')', 0)
  end
  return true
end

function M.install(job, update, start, finish)
  async.run(ensure_package, vim.schedule_wrap(finish), job, update, start)
end

-- Validate all removal candidates before the first uninstall. A malformed
-- receipt would otherwise abort cleanup partway through the package list.
function M.removals(known, expected)
  local packages = {}
  for _, name in ipairs(registry.get_installed_package_names()) do
    if known[name] and not expected[name] then
      local pkg = registry.get_package(name)
      assert(not active_handle(pkg) and (v1 or not pkg:is_uninstalling()), name .. ' is busy')
      -- Mason counts every directory under packages/ as an installation.
      local receipt = pkg:get_receipt():or_else_throw(name .. ' has no Mason receipt')
      assert(receipt.name == name and type(receipt.links) == 'table', name .. ' has an invalid Mason receipt')
      table.insert(packages, pkg)
    end
  end
  table.sort(packages, function(a, b)
    return a.name < b.name
  end)
  return packages
end

function M.uninstall(pkg, callback)
  if v1 then
    local removed = pkg:uninstall()
    callback(removed, 'package was not removed')
  else
    pkg:uninstall({}, vim.schedule_wrap(callback))
  end
end

return M
