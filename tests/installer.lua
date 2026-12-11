-- Run on Neovim 0.12 or newer with one Mason release on the runtime path per process.
-- nvim --headless -u NONE -i NONE --cmd 'set rtp+=/path/to/mason.nvim' -l tests/installer.lua
vim.opt.runtimepath:prepend '.'
-- Give each process its own receipts, debounce stamp and package installation directory.
local root = vim.fn.tempname()
for _, dir in ipairs { 'data', 'state', 'cache' } do
  vim.env['XDG_' .. dir:upper() .. '_HOME'] = root .. '/' .. dir
end

-- XDG paths changed after startup, so create Mason's log directory in the fixture.
vim.fn.mkdir(vim.fn.stdpath 'log', 'p')

local v1 = require('mason.version').MAJOR_VERSION == 1
-- Mason resolves a Lua registry through require(). Seed those modules in memory
-- so the real installer can exercise successful and failed builds without downloads.
local index = {}
package.loaded['test-registry'] = index
for _, name in ipairs { 'tool', 'spare', 'broken' } do
  local module = 'test-registry.' .. name
  index[name] = module
  local spec = {
    schema = 'registry+v1',
    name = name,
    description = 'Offline installer test',
    homepage = 'https://example.org',
    licenses = {},
    languages = {},
    categories = {},
    source = {
      id = 'pkg:generic/' .. name .. '@2.0.0',
      build = { run = name == 'broken' and 'exit 1' or 'echo installed' },
    },
  }
  -- A v1 Lua registry supplies package objects. A v2 registry supplies their specs.
  package.loaded[module] = v1 and require('mason-core.package').new(spec) or spec
end
require('mason').setup { registries = { 'lua:test-registry' }, install_root_dir = root .. '/mason' }

local installer = require 'mason-tool-installer'
local valid, err = pcall(installer.setup, { integrations = 'invalid' })
assert(not valid and tostring(err):find('integrations: expected table', 1, true), tostring(err))
installer.setup { run_on_start = false }
vim.cmd 'runtime plugin/mason-tool-installer.lua'
-- Drive the public commands and capture their notifications and User events.
-- results[n] is the successful-install list from the nth completed run.
local results, messages, starts = {}, {}, 0
vim.notify = function(msg)
  table.insert(messages, msg)
end
vim.api.nvim_create_autocmd('User', {
  pattern = 'MasonToolsStartingInstall',
  callback = function()
    starts = starts + 1
  end,
})
vim.api.nvim_create_autocmd('User', {
  pattern = 'MasonToolsUpdateCompleted',
  callback = function(event)
    table.insert(results, event.data)
  end,
})

local function equal(expected, actual)
  assert(
    vim.deep_equal(expected, actual),
    ('expected %s, got %s\n%s'):format(vim.inspect(expected), vim.inspect(actual), table.concat(messages, '\n'))
  )
end

-- An empty tool list still produces a completion event.
vim.cmd 'MasonToolsInstallSync'
equal({ {} }, results)
equal(0, starts)
equal('No tools were installed or updated.', messages[#messages])

-- Two entries request the same pin. Only one install should be reported, even
-- alongside a missing registry entry, a failing build and an entry skipped by its condition.
local pin = { [1] = 'tool', version = '1.0.0' }
installer.setup {
  ensure_installed = {
    pin,
    pin,
    'unknown',
    'broken',
    {
      [1] = 'absent',
      condition = function()
        return false
      end,
    },
  },
}
vim.cmd 'MasonToolsInstallSync'
equal({ 'tool' }, results[2])
equal(1, starts)
assert(table.concat(messages, '\n'):find('unknown', 1, true))
assert(table.concat(messages, '\n'):find('broken: failed to install', 1, true))
local registry = require 'mason-registry'
local pkg = registry.get_package 'tool'
local function installed_version()
  if not v1 then
    return pkg:get_installed_version()
  end
  local value
  pkg:get_installed_version(function(ok, version)
    assert(ok, version)
    value = version
  end)
  return value
end
equal('1.0.0', installed_version())

-- Updating a pinned tool keeps its version. Once unpinned, Install leaves it
-- alone and Update advances it to the version advertised by the test registry.
installer.setup { ensure_installed = { pin } }
vim.cmd 'MasonToolsUpdateSync'
equal({}, results[3])
equal(1, starts)

installer.setup { ensure_installed = { 'tool' } }
vim.cmd 'MasonToolsInstallSync'
equal('1.0.0', installed_version())
vim.cmd 'MasonToolsUpdateSync'
equal('2.0.0', installed_version())
equal({ 'tool' }, results[5])

-- An overlapping sync run must wait for an in-flight install and keep its own event data.
installer.setup { ensure_installed = { 'spare' } }
vim.cmd 'MasonToolsInstall'
vim.cmd 'MasonToolsInstallSync'
assert(vim.wait(3000, function()
  return #results == 7
end))
equal({ 'spare' }, vim.list_extend(vim.deepcopy(results[6]), results[7]))

-- A recent legacy stamp suppresses startup, while manual installation still corrects pins.
local basename = '/mason-tool-installer-debounce'
vim.fn.mkdir(vim.fn.stdpath 'data', 'p')
vim.fn.writefile({ tostring(os.time()) }, vim.fn.stdpath 'data' .. basename)
installer.setup { ensure_installed = { pin }, debounce_hours = 5, run_on_start = true }
installer.run_on_start()
vim.wait(100, function()
  return #results > 7
end)
equal(7, #results)
vim.cmd 'MasonToolsInstallSync'
equal('1.0.0', installed_version())
equal(0, vim.fn.filereadable(vim.fn.stdpath 'state' .. basename))
vim.fn.writefile({ 'invalid' }, vim.fn.stdpath 'data' .. basename)
installer.run_on_start()
assert(vim.wait(3000, function()
  return #results == 9
end))
equal(1, vim.fn.filereadable(vim.fn.stdpath 'state' .. basename))

-- Clean preserves disabled entries and ignores installations missing from the registry.
installer.setup { ensure_installed = { {
  [1] = 'tool',
  condition = function()
    return false
  end,
} } }
vim.fn.mkdir(root .. '/mason/packages/orphan', 'p')
vim.cmd 'MasonToolsClean'
assert(vim.wait(3000, function()
  return not registry.is_installed 'spare'
end))
assert(registry.is_installed 'tool')
assert(registry.is_installed 'orphan')

-- Mapping API shape belongs to mason-lspconfig. Either shape can accompany either Mason major.
for _, key in ipairs { 'lspconfig_to_mason', 'lspconfig_to_package' } do
  local reads = 0
  package.loaded['mason-lspconfig'] = {
    get_mappings = function()
      reads = reads + 1
      return { [key] = { alias = 'tool' } }
    end,
  }
  installer.setup { ensure_installed = { 'alias', 'alias' } }
  vim.cmd 'MasonToolsInstallSync'
  equal(1, reads)
  equal('No tools were installed or updated.', messages[#messages])
end

-- Changing integrations while a registry refresh is pending only affects later commands.
local completed = #results
vim.cmd 'MasonToolsInstall'
installer.setup { integrations = { ['mason-lspconfig'] = false } }
assert(vim.wait(3000, function()
  return #results == completed + 1
end))
equal('No tools were installed or updated.', messages[#messages])
vim.cmd 'MasonToolsInstallSync'
assert(messages[#messages]:find('alias', 1, true))

if not v1 then
  -- A custom destination must preserve an existing global copy. With no global
  -- copy, the custom install succeeds and a second check finds its receipt there.
  local location = require('mason-core.installer.InstallLocation'):new(root .. '/other')
  installer.setup { ensure_installed = { { [1] = 'tool', location = location } } }
  vim.cmd 'MasonToolsInstallSync'
  equal(nil, pkg:get_installed_version(location))
  equal('1.0.0', installed_version())
  assert(messages[#messages]:find('would remove the global Mason installation', 1, true))

  installer.setup { ensure_installed = { { [1] = 'spare', location = location } } }
  vim.cmd 'MasonToolsInstallSync'
  local spare = registry.get_package 'spare'
  equal('2.0.0', spare:get_installed_version(location))
  assert(not spare:is_installed(), 'custom install created a global copy')
  vim.cmd 'MasonToolsInstallSync'
  equal({}, results[#results])
end

print('Installer regression checks passed on ' .. require('mason.version').VERSION)
