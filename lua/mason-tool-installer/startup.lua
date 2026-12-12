local config = require 'mason-tool-installer.config'
local M = {}
local pending

local function read_timestamp(path)
  local file = io.open(path)
  if file then
    local last = tonumber(file:read '*l')
    file:close()
    return last
  end
end

local function can_run(hours)
  local dir = vim.fn.stdpath 'state'
  local filename = '/mason-tool-installer-debounce'
  -- Honor the previous data-directory stamp until the first write to state.
  local last = read_timestamp(dir .. filename) or read_timestamp(vim.fn.stdpath 'data' .. filename)
  local now = os.time()
  if last and now >= last and now - last < hours * 3600 then
    return false
  end

  -- A read-only state directory should not prevent startup checks.
  pcall(vim.fn.mkdir, dir, 'p')
  local file = io.open(dir .. filename, 'w')
  if file then
    file:write(tostring(now))
    file:close()
  end
  return true
end

function M.schedule()
  if pending and not pending:is_closing() then
    pending:close()
  end
  pending = nil
  if not config.current.run_on_start then
    return
  end

  local timer
  timer = vim.defer_fn(function()
    -- Closing a timer cannot cancel a callback already in Neovim's event queue.
    if pending ~= timer then
      return
    end
    pending = nil
    local hours = config.current.debounce_hours
    if not hours or can_run(hours) then
      require('mason-tool-installer').check_install()
    end
  end, config.current.start_delay)
  pending = timer
end

function M.reconfigure()
  if pending then
    M.schedule()
  end
end

return M
