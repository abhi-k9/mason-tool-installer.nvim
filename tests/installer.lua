-- Run each case in a new Neovim process so package caches, timers, events and
-- configuration cannot leak across cases. See README.md for the entry point.
local cases = {}
local function test(name, callback)
  cases[#cases + 1] = { name = name, run = callback }
end

local messages, results, starts = {}, {}, 0

local function equal(expected, actual)
  assert(
    vim.deep_equal(expected, actual),
    ('expected %s, got %s\n%s'):format(vim.inspect(expected), vim.inspect(actual), table.concat(messages, '\n'))
  )
end

local function contains(text)
  assert(table.concat(messages, '\n'):find(text, 1, true), vim.inspect(messages))
end

local function wait_for(predicate)
  assert(vim.wait(3000, predicate), 'timed out: ' .. vim.inspect(messages))
end

local function installed_version(f, name)
  local pkg = f.registry.get_package(name)
  if not f.v1 then
    return pkg:get_installed_version()
  end
  local value
  pkg:get_installed_version(function(ok, version)
    assert(ok, version)
    value = version
  end)
  return value
end

test('empty list and skipped entries', function(f)
  f.installer.setup { ensure_installed = {} }
  vim.cmd 'MasonToolsInstallSync'
  equal({ {} }, results)
  equal(0, starts)
  contains 'No tools were installed or updated.'
  local refreshes = 0
  f.registry.refresh = function(callback)
    refreshes = refreshes + 1
    callback(true)
  end
  f.installer.setup {
    ensure_installed = {
      { [1] = 'missing', condition = false },
      {
        [1] = 'also-missing',
        condition = function()
          return false
        end,
      },
      { [1] = 'system-tool', system = 'sh' },
    },
  }
  vim.cmd 'MasonToolsUpdateSync'
  equal(0, refreshes)
  equal({}, results[#results])
end)

test('validation and atomic registration', function(f)
  f.installer.setup { ensure_installed = { 'tool' } }
  for _, settings in ipairs {
    { integrations = 'invalid' },
    { start_delay = -1 },
    { debounce_hours = -1 },
    { sync_timeout = 0 },
    { ensure_installed = { {} } },
    { ensure_installed = { { [1] = 'tool', auto_update = 'false' } } },
    { ensure_installed = { { [1] = 'tool', condition = 0 } } },
    { ensure_installed = { { [1] = 'tool', target = false } } },
    { ensure_installed = { { [1] = 'tool', version = '^invalid' } } },
    { ensure_installed = { { [1] = 'tool', version = '>^1.2' } } },
    { ensure_installed = { { [1] = 'tool', version_range = '>=1 <2' } } },
    { ensure_installed = { { [1] = 'tool', version = '1', version_range = '*' } } },
  } do
    local ok = pcall(f.installer.setup, settings)
    equal(false, ok)
  end
  local ok = pcall(f.installer.register, { 'spare', { [1] = 'bad', typo = true } })
  equal(false, ok)
  vim.cmd 'MasonToolsInstallSync'
  equal({ 'tool' }, results[#results])
end)

test('single attempt per package and isolated failures', function(f)
  local pin = { [1] = 'tool', version = '1.0.0' }
  f.installer.setup {
    ensure_installed = {
      pin,
      pin,
      'unknown',
      'broken',
      'broken',
      'broken',
      {
        [1] = 'spare',
        condition = function()
          error 'predicate error'
        end,
      },
    },
  }
  equal(false, f.installer.check_install(false, true))
  equal({ { 'tool' } }, results)
  equal(1, starts)
  contains 'unknown'
  contains 'broken: failed to install'
  contains 'predicate error'
  equal(1, #vim.tbl_filter(function(msg)
    return msg == 'broken: installing'
  end, messages))
  equal('1.0.0', installed_version(f, 'tool'))
end)

test('exact pins and update policies', function(f)
  f.installer.setup { ensure_installed = { { [1] = 'tool', version = '1.0.0' } } }
  vim.cmd 'MasonToolsInstallSync'
  vim.cmd 'MasonToolsUpdateSync'
  equal({}, results[#results])
  equal(1, starts)
  equal('1.0.0', installed_version(f, 'tool'))
  f.installer.setup { auto_update = true, ensure_installed = { { [1] = 'tool', auto_update = false } } }
  equal(true, f.installer.check_install(nil, true))
  equal('1.0.0', installed_version(f, 'tool'))
  f.installer.setup { ensure_installed = { 'tool' } }
  vim.cmd 'MasonToolsInstallSync'
  equal('1.0.0', installed_version(f, 'tool'))
  vim.cmd 'MasonToolsUpdateSync'
  equal('2.0.0', installed_version(f, 'tool'))
  equal({ 'tool' }, results[#results])
  vim.cmd 'MasonToolsUpdateSync'
  equal({}, results[#results])
end)

test('configuration snapshots and dynamic registration', function(f)
  local pin = { [1] = 'tool', version = '1.0.0' }
  local tools = { pin }
  f.installer.setup { ensure_installed = tools }
  vim.schedule(function()
    table.remove(tools)
    pin.version = '2.0.0'
    f.installer.register { 'spare' }
  end)
  vim.cmd 'MasonToolsInstallSync'
  equal({ 'tool' }, results[#results])
  equal('1.0.0', installed_version(f, 'tool'))
  vim.cmd 'MasonToolsInstallSync'
  equal({ 'spare' }, results[#results])
  equal('1.0.0', installed_version(f, 'tool'))
end)

test('installation checks only guard actual work after refresh', function(f)
  local calls, ready, refreshed = 0, false, false
  local refresh = f.registry.refresh
  f.registry.refresh = function(callback)
    refresh(function(...)
      refreshed = true
      callback(...)
    end)
  end
  local function check(name)
    equal(true, refreshed)
    equal('tool', name)
    calls = calls + 1
    return ready
  end
  local entry = { [1] = 'tool', version = '1.0.0', install_condition = check }
  f.installer.setup {
    ensure_installed = { 'tool', entry, entry, { [1] = 'spare', condition = false, install_condition = check } },
  }
  equal(true, f.installer.check_install(false, true))
  equal(1, calls)
  equal(0, starts)
  equal({ {} }, results)
  ready = true
  vim.cmd 'MasonToolsInstallSync'
  vim.cmd 'MasonToolsUpdateSync'
  equal('1.0.0', installed_version(f, 'tool'))
  equal(2, calls)
  entry.version = nil
  f.installer.setup { ensure_installed = { entry } }
  equal(true, f.installer.check_install(nil, true))
  equal(2, calls)
  ready = false
  vim.cmd 'MasonToolsUpdateSync'
  equal('1.0.0', installed_version(f, 'tool'))
  equal({}, f.installer.clean { dry_run = true })
  equal(3, calls)
  ready = true
  vim.cmd 'MasonToolsUpdateSync'
  vim.cmd 'MasonToolsUpdateSync'
  equal('2.0.0', installed_version(f, 'tool'))
  equal(4, calls)
  equal(2, starts)
end)

test('all installation checks must pass and invalid results fail only that job', function(f)
  local function allow()
    return true
  end
  f.installer.setup {
    ensure_installed = {
      { [1] = 'tool', install_condition = allow },
      {
        [1] = 'tool',
        install_condition = function()
          return false
        end,
      },
      {
        [1] = 'broken',
        install_condition = function()
          error 'cannot check'
        end,
      },
      {
        [1] = 'solidity',
        install_condition = function()
          return nil
        end,
      },
      'spare',
    },
  }
  equal(false, f.installer.check_install(false, true))
  contains 'cannot check'
  contains 'install_condition result'
  equal({ { 'spare' } }, results)
  equal(false, f.registry.is_installed 'tool')
end)

test('overlap and per-run events', function(f)
  local checks = 0
  f.installer.setup {
    ensure_installed = {
      {
        [1] = 'spare',
        install_condition = function()
          checks = checks + 1
          return true
        end,
      },
    },
  }
  vim.cmd 'MasonToolsInstall'
  equal(nil, f.installer.clean())
  contains 'Wait for pending installer checks'
  vim.cmd 'MasonToolsInstallSync'
  wait_for(function()
    return #results == 2
  end)
  equal(1, checks)
  equal({ 'spare' }, vim.list_extend(vim.deepcopy(results[1]), results[2]))
  equal(1, starts)
end)

test('failed registry refresh still uses cached packages', function(f)
  f.installer.setup { ensure_installed = { 'tool' } }
  vim.cmd 'MasonToolsInstallSync'
  f.registry.refresh = function(callback)
    callback(false, 'offline')
  end
  f.installer.register { 'spare' }
  equal(false, f.installer.check_install(false, true))
  contains 'Registry refresh failed'
  equal({ 'spare' }, results[#results])
  f.registry.refresh = function()
    error 'registry exception'
  end
  equal(false, f.installer.check_install(false, true))
  contains 'registry exception'
  equal(3, #results)
  equal({}, f.installer.clean { dry_run = true })
end)

test('canonical names, lazy integrations and changing settings', function(f)
  local reads, loads = 0, 0
  package.preload['mason-lspconfig'] = function()
    loads = loads + 1
    return {
      get_mappings = function()
        reads = reads + 1
        return { lspconfig_to_package = { solidity = 'solidity-ls', alias = 'tool' } }
      end,
    }
  end
  package.loaded['mason-null-ls.mappings.source'] = {
    getPackageFromNullLs = function(name)
      return name:gsub('_', '-')
    end,
  }
  package.loaded['mason-nvim-dap.mappings.source'] = { nvim_dap_to_package = { debug_alias = 'spare' } }
  f.installer.setup { ensure_installed = { 'glsl_analyzer', 'solidity' } }
  vim.cmd 'MasonToolsInstallSync'
  equal(0, loads)
  equal({ 'glsl_analyzer', 'solidity' }, vim.fn.sort(results[#results]))
  equal({}, f.installer.clean { dry_run = true })
  f.installer.setup { ensure_installed = { 'alias', 'tool', 'alias', 'debug_alias' } }
  local before = #results
  vim.cmd 'MasonToolsInstall'
  f.installer.setup { integrations = { ['mason-lspconfig'] = false } }
  wait_for(function()
    return #results == before + 1
  end)
  equal({ 'spare', 'tool' }, vim.fn.sort(results[#results]))
  equal(1, reads)
  equal(false, f.installer.check_install(false, true))
  contains 'alias'
end)

test('conflicting aliases and compatible duplicates', function(f)
  package.loaded['mason-lspconfig'] = {
    get_mappings = function()
      return { lspconfig_to_mason = { alias = 'tool' } }
    end,
  }
  f.installer.setup {
    ensure_installed = {
      { [1] = 'alias', version = '1.0.0' },
      { [1] = 'tool', version = '2.0.0' },
      'spare',
    },
  }
  equal(false, f.installer.check_install(false, true))
  equal({ 'spare' }, results[#results])
  contains 'conflicting version'
  equal(nil, f.installer.clean { dry_run = true })
  f.installer.setup { ensure_installed = { 'alias', { [1] = 'tool', version = '1.0.0' } } }
  vim.cmd 'MasonToolsInstallSync'
  equal('1.0.0', installed_version(f, 'tool'))
end)

test('cleanup preflight, preview, orphan and disabled entries', function(f)
  f.installer.register {}
  equal(nil, f.installer.clean())
  contains 'Configure ensure_installed'
  f.installer.setup { ensure_installed = { 'tool', 'spare', 'solidity' } }
  vim.cmd 'MasonToolsInstallSync'
  f.index.solidity = nil
  if not f.v1 then
    assert(f.registry.sources:iterate()():install():is_success(), 'failed to reload test registry')
    f.registry.get_package 'solidity' -- cache the synthetic package from its receipt
  end
  f.installer.setup { ensure_installed = { 'missing_alias' } }
  vim.cmd 'MasonToolsClean'
  contains 'Cleanup aborted'
  equal(3, #f.registry.get_installed_package_names())
  f.installer.setup { ensure_installed = { { [1] = 'tool', condition = false } } }
  vim.cmd 'MasonToolsClean --dry-run'
  contains 'Would uninstall: spare'
  equal({ 'spare' }, f.installer.clean { dry_run = true })
  equal(3, #f.registry.get_installed_package_names())
  vim.cmd 'MasonToolsClean'
  wait_for(function()
    return not f.registry.is_installed 'spare'
  end)
  equal(true, f.registry.is_installed 'tool')
  equal(true, f.registry.is_installed 'solidity')
end)

test('corrupt receipt prevents partial cleanup', function(f)
  f.installer.setup { ensure_installed = { 'spare', 'tool' } }
  vim.cmd 'MasonToolsInstallSync'
  local receipt = f.root .. '/mason/packages/tool/mason-receipt.json'
  vim.fn.writefile({ '{broken' }, receipt)
  f.installer.setup { ensure_installed = {} }
  equal(nil, f.installer.clean())
  contains 'Cleanup aborted'
  vim.fn.writefile({ '{}' }, receipt)
  equal(nil, f.installer.clean())
  contains 'invalid Mason receipt'
  vim.fn.delete(receipt)
  equal(nil, f.installer.clean())
  contains 'no Mason receipt'
  equal(2, #f.registry.get_installed_package_names())
end)

test('delayed startup cancellation and debounce migration', function(f)
  local stamp = '/mason-tool-installer-debounce'
  f.installer.setup { ensure_installed = { 'tool' }, run_on_start = true, start_delay = 10, debounce_hours = 5 }
  f.installer.run_on_start()
  f.installer.setup { run_on_start = false }
  vim.wait(60, function()
    return #results > 0
  end)
  equal({}, results)
  vim.fn.mkdir(vim.fn.stdpath 'data', 'p')
  vim.fn.writefile({ tostring(os.time()) }, vim.fn.stdpath 'data' .. stamp)
  f.installer.setup { run_on_start = true }
  f.installer.run_on_start()
  vim.wait(60, function()
    return #results > 0
  end)
  equal({}, results)
  vim.cmd 'MasonToolsInstallSync'
  equal({ 'tool' }, results[#results])
  equal(0, vim.fn.filereadable(vim.fn.stdpath 'state' .. stamp))
  vim.fn.writefile({ 'invalid' }, vim.fn.stdpath 'data' .. stamp)
  f.installer.run_on_start()
  wait_for(function()
    return #results == 2
  end)
  equal(1, vim.fn.filereadable(vim.fn.stdpath 'state' .. stamp))
end)

test('system executables beyond the Mason bin directory', function(f)
  local bin = f.root .. '/mason/bin'
  local external = f.root .. '/external'
  for _, dir in ipairs { bin, external } do
    vim.fn.mkdir(dir, 'p')
    vim.fn.writefile({ '#!/bin/sh', 'exit 0' }, dir .. '/tool')
    vim.fn.setfperm(dir .. '/tool', 'rwxr-xr-x')
  end
  vim.env.PATH = bin .. ':' .. external .. ':/usr/bin:/bin'
  f.installer.setup { ensure_installed = { { [1] = 'tool', system = true } } }
  vim.cmd 'MasonToolsInstallSync'
  equal({}, results[#results])
  vim.env.PATH = bin .. ':/usr/bin:/bin'
  vim.cmd 'MasonToolsInstallSync'
  equal({ 'tool' }, results[#results])
end)

test('semantic ranges and unavailable versions', function(f)
  -- Supply an offline version list at the provider boundary. Mason still
  -- compiles the package, validates the selected tag and writes its receipt.
  local provider = require(
    f.v1 and 'mason-core.installer.registry.providers.generic' or 'mason-core.installer.compiler.compilers.generic'
  )
  local versions = { 'v1.10.0', 'v1.11.0-rc.1', 'v2.0.0', 'v1.9.0', 'nightly' }
  local calls = 0
  provider.get_versions = function()
    calls = calls + 1
    return require('mason-core.result').success(versions)
  end
  f.installer.setup { ensure_installed = { { [1] = 'tool', version = '^1.2.0' } } }
  vim.cmd 'MasonToolsInstallSync'
  equal('v1.10.0', installed_version(f, 'tool'))
  local before = calls
  table.insert(versions, 'v1.12.0')
  vim.cmd 'MasonToolsInstallSync'
  equal(before, calls)
  vim.cmd 'MasonToolsUpdateSync'
  equal('v1.12.0', installed_version(f, 'tool'))
  f.installer.setup { ensure_installed = { { [1] = 'tool', version_range = '1.9' } } }
  vim.cmd 'MasonToolsInstallSync'
  equal('v1.9.0', installed_version(f, 'tool'))
  f.installer.setup { ensure_installed = { { [1] = 'tool', version = '^3.0.0' } } }
  equal(false, f.installer.check_install(true, true))
  contains 'No available version'
  provider.get_versions = function()
    return require('mason-core.result').failure 'No version provider'
  end
  equal(false, f.installer.check_install(true, true))
  contains 'Cannot list versions for ^3.0.0'
  contains 'No version provider'
  equal('v1.9.0', installed_version(f, 'tool'))
end)

test('v1 failure with long stderr', function(f)
  if not f.v1 then
    return
  end
  local pkg = f.registry.get_package 'broken'
  pkg.install = function(self)
    local stderr = { string.rep('x', 64 * 1024), '\r\nfinal diagnostic\r\n' }
    self:emit('install:failed', { stdio = { buffers = { stderr = stderr } } })
  end
  f.installer.setup { ensure_installed = { 'broken' } }
  equal(false, f.installer.check_install(false, true))
  contains 'failed to install (final diagnostic)'
end)

test('receipt errors on v1 and custom location protection on v2', function(f)
  f.installer.setup { ensure_installed = { { [1] = 'tool', version = '1.0.0' } } }
  vim.cmd 'MasonToolsInstallSync'
  if f.v1 then
    vim.fn.delete(f.root .. '/mason/packages/tool/mason-receipt.json')
    f.installer.setup { ensure_installed = { 'tool' } }
    equal(false, f.installer.check_install(true, true))
    contains 'Unable to get receipt'
    return
  end
  local location = require('mason-core.installer.InstallLocation'):new(f.root .. '/other')
  f.installer.setup { ensure_installed = { { [1] = 'tool', location = location } } }
  equal(false, f.installer.check_install(false, true))
  contains 'would remove the global Mason installation'
  equal('1.0.0', installed_version(f, 'tool'))
  equal(nil, f.registry.get_package('tool'):get_installed_version(location))
  f.installer.setup { ensure_installed = { { [1] = 'spare', location = location } } }
  vim.cmd 'MasonToolsInstallSync'
  local spare = f.registry.get_package 'spare'
  equal('2.0.0', spare:get_installed_version(location))
  equal(false, spare:is_installed())
  vim.cmd 'MasonToolsInstallSync'
  equal({}, results[#results])
end)

test('timeout, late callback and retry', function(f)
  f.installer.setup { ensure_installed = { 'tool' }, sync_timeout = 50 }
  local refresh, late = f.registry.refresh, nil
  f.registry.refresh = function(callback)
    late = callback
  end
  equal(false, f.installer.check_install(false, true))
  contains 'Timed out'
  late(true)
  f.registry.refresh = refresh
  f.installer.setup { sync_timeout = 5000 }
  equal(true, f.installer.check_install(false, true))
  equal({ {}, { 'tool' } }, results)
  equal(1, starts)
end)

test('health checks validate names without running user code or refreshing', function(f)
  f.installer.setup { ensure_installed = { 'tool' } }
  vim.cmd 'MasonToolsInstallSync'
  local calls = 0
  local function record_call()
    calls = calls + 1
  end
  f.registry.refresh = record_call
  f.installer.setup { ensure_installed = { { [1] = 'unknown', condition = record_call } } }
  vim.cmd 'checkhealth mason-tool-installer'
  -- Neovim 0.13 schedules health checks after opening the report buffer.
  wait_for(function()
    local report = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
    return report:find('Mason v', 1, true) and report:find('Unknown Mason package', 1, true) ~= nil
  end)
  equal(0, calls)
  equal(1, starts)
end)

test('native help tags', function(f)
  local doc = f.root .. '/doc'
  vim.fn.mkdir(doc, 'p')
  assert(vim.uv.fs_copyfile('doc/mason-tool-installer.txt', doc .. '/mason-tool-installer.txt'))
  vim.opt.runtimepath:prepend(f.root)
  vim.cmd.helptags(vim.fn.fnameescape(doc))
  for _, tag in ipairs {
    'mason-tool-installer',
    ':MasonToolsInstall',
    ':MasonToolsInstallSync',
    ':MasonToolsUpdate',
    ':MasonToolsUpdateSync',
    ':MasonToolsClean',
    'mason-tool-installer.register()',
    'mason-tool-installer.check_install()',
    'MasonToolsUpdateCompleted',
  } do
    vim.cmd.help(tag)
    assert(vim.api.nvim_get_current_line():find('*' .. tag .. '*', 1, true), tag)
  end
end)

local selected = tonumber(arg[1])
if selected then
  local fixture = dofile 'tests/fixture.lua'
  vim.notify = function(message)
    table.insert(messages, message)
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
  return cases[selected].run(fixture)
end

local version_file =
  assert(vim.api.nvim_get_runtime_file('lua/mason/version.lua', false)[1], 'Add Mason to runtimepath')
local mason_dir = vim.fn.fnamemodify(version_file, ':h:h:h')
local function headless(args, code, name)
  local cmd = {
    vim.v.progpath,
    '--headless',
    '-u',
    'NONE',
    '-i',
    'NONE',
    '--cmd',
    'lua vim.opt.runtimepath:append(vim.env.MASON_TEST_PATH)',
  }
  local result =
    vim.system(vim.list_extend(cmd, args), { env = { MASON_TEST_PATH = mason_dir }, text = true }):wait(15000)
  assert(result.code == code, ('%s, exit %d\n%s%s'):format(name, result.code, result.stderr, result.stdout))
  return result.stderr .. result.stdout
end

for i, case in ipairs(cases) do
  headless({ '-l', 'tests/installer.lua', tostring(i) }, 0, case.name)
end
for _, command in ipairs { 'MasonToolsInstallSync', 'MasonToolsUpdateSync' } do
  for _, tool in ipairs { 'tool', 'broken' } do
    local setup = ("+lua dofile('tests/fixture.lua').installer.setup { ensure_installed = { '%s' } }"):format(tool)
    local output = headless({ setup, '+' .. command, '+qa' }, tool == 'broken' and 1 or 0, command)
    assert(output:find(tool .. ': ', 1, true), output)
  end
end
print('Installer regression checks passed on ' .. require('mason.version').VERSION)
