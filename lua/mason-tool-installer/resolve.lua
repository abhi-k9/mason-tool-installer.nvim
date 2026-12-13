local M = {}

-- Check all of PATH even when Mason's wrapper is first. Compare the directories
-- rather than resolving the executable, since a package may link to a system file.
local function on_path(entry)
  local binary = entry.system == true and entry.name or entry.system
  local windows = vim.fn.has 'win32' == 1
  local function directory(path)
    local dir = vim.uv.fs_realpath(path) or vim.fs.normalize(path)
    return windows and dir:lower() or dir
  end
  local mason_bin = directory(vim.fs.joinpath(require('mason.settings').current.install_root_dir, 'bin'))
  local custom_bin = entry.opts.location and directory(entry.opts.location:bin())
  for dir in vim.gsplit(vim.env.PATH or '', windows and ';' or ':', { plain = true, trimempty = true }) do
    if vim.fn.executable(vim.fs.joinpath(dir, binary)) == 1 then
      local path = directory(dir)
      if path ~= mason_bin and path ~= custom_bin then
        return true
      end
    end
  end
  return false
end

-- Evaluate eligibility once, before doing registry or optional integration work.
function M.active(entries, report)
  local active = {}
  for _, entry in ipairs(entries) do
    local ok, enabled = pcall(function()
      local condition = entry.condition
      if type(condition) == 'function' then
        condition = condition()
        vim.validate('condition result', condition, 'boolean')
      end
      return condition ~= false and not (entry.system and on_path(entry))
    end)
    if not ok then
      report(entry.name .. ': ' .. tostring(enabled))
    elseif enabled then
      table.insert(active, entry)
    end
  end
  return active
end

local function mapper(enabled, known)
  local cache = {}
  local function integration(name, path)
    if not enabled[name] then
      return
    end
    if cache[name] == nil then
      local ok, module = pcall(require, path or name)
      cache[name] = ok and module or false
    end
    return cache[name]
  end

  local lsp_names
  return function(name)
    if known[name] then
      return name
    end
    -- Each adapter sees the original name. In particular null-ls substitutes
    -- hyphens for underscores even when it doesn't recognize a source.
    local lsp = integration 'mason-lspconfig'
    if lsp and not lsp_names then
      local mappings = lsp.get_mappings()
      lsp_names = mappings.lspconfig_to_package or mappings.lspconfig_to_mason
    end
    local candidate = lsp_names and lsp_names[name]
    if known[candidate] then
      return candidate
    end
    local null_ls = integration('mason-null-ls', 'mason-null-ls.mappings.source')
    candidate = null_ls and null_ls.getPackageFromNullLs(name)
    if known[candidate] then
      return candidate
    end
    local dap = integration('mason-nvim-dap', 'mason-nvim-dap.mappings.source')
    candidate = dap and dap.nvim_dap_to_package[name]
    if known[candidate] then
      return candidate
    end
    error(('Unknown Mason package or alias %q. Check :Mason and enabled integrations.'):format(name), 0)
  end
end

-- Merge compatible declarations. A collision invalidates the entire job before
-- either version can be installed. A plain name can be refined by a later pin.
local function merge(job, entry)
  local opts = job.opts
  if (opts.version and entry.version_range) or (job.version_range and entry.opts.version) then
    return 'version'
  end
  for _, key in ipairs { 'version_range', 'auto_update' } do
    local value = entry[key]
    if value ~= nil then
      if job[key] ~= nil and job[key] ~= value then
        return key
      end
      job[key] = value
    end
  end
  -- A plain name or an alias must never bypass another entry's prerequisite.
  if entry.install_condition then
    job.checks = job.checks or {}
    if not vim.list_contains(job.checks, entry.install_condition) then
      table.insert(job.checks, entry.install_condition)
    end
  end
  for key, value in pairs(entry.opts) do
    if key ~= 'location' and opts[key] ~= nil and opts[key] ~= value then
      return key
    end
    opts[key] = value
  end
end

function M.plan(entries, enabled, known, report)
  local resolve = mapper(enabled, known)
  local ordered, by_key = {}, {}
  local global = vim.fs.normalize(require('mason.settings').current.install_root_dir)
  for _, entry in ipairs(entries) do
    local ok, name = pcall(resolve, entry.name)
    if not ok then
      report(tostring(name))
    else
      local location = entry.opts.location
      local key = name .. '\0' .. (location and vim.fs.normalize(location:get_dir()) or global)
      local job = by_key[key]
      if not job then
        job = { name = name, opts = {} }
        by_key[key] = job
        table.insert(ordered, job)
      end
      if not job.invalid then
        local conflict = merge(job, entry)
        if conflict then
          job.invalid = true
          report(('%s: conflicting %s options'):format(name, conflict))
        end
      end
    end
  end
  return vim.tbl_filter(function(job)
    return not job.invalid
  end, ordered)
end

return M
