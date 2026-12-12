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
for _, name in ipairs { 'tool', 'spare', 'broken', 'glsl_analyzer', 'solidity', 'solidity-ls' } do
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
installer.setup { run_on_start = false, sync_timeout = 5000 }
vim.cmd 'runtime plugin/mason-tool-installer.lua'

return {
  root = root,
  v1 = v1,
  index = index,
  installer = installer,
  registry = require 'mason-registry',
}
