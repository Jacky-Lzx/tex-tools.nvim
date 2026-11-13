-- Server-owned project watches for the optional command build route.
local M = {}
local sessions = setmetatable({}, { __mode = 'k' })
local epoch = 0

local function supports(client, command)
  local provider = (client.server_capabilities or {}).executeCommandProvider or {}
  return vim.tbl_contains(provider.commands or {}, command)
end

local function session(client)
  if not sessions[client] then
    sessions[client] = { enabled = true, roots = {}, roots_by_uri = {}, pending = {} }
  end
  return sessions[client]
end

local function stop(client, root)
  client:request('workspace/executeCommand', { command = 'latex.watch.stop', arguments = { root } }, function() end)
end

function M.enabled(bufnr)
  local client = require('tex-tools.lsp.command_build').client(bufnr)
  return client
      and supports(client, 'latex.watch.start')
      and supports(client, 'latex.watch.stop')
      and session(client).enabled
    or false
end

function M.attach(client, bufnr)
  if client.name ~= require('tex-tools.config').options.build.lsp then
    return
  end
  local file = vim.api.nvim_buf_get_name(bufnr)
  if not file:lower():match('%.tex$') or vim.fn.filereadable(file) ~= 1 then
    return
  end
  local state = session(client)
  local uri = vim.uri_from_bufnr(bufnr)
  if not state.enabled or state.pending[uri] or state.roots[state.roots_by_uri[uri]] then
    return
  end
  if not supports(client, 'latex.watch.start') or not supports(client, 'latex.watch.stop') then
    return -- Explicit manual builds remain available with older build services.
  end
  state.pending[uri] = true
  local generation = epoch
  local accepted = client:request('workspace/executeCommand', {
    command = 'latex.watch.start',
    arguments = { uri },
  }, function(err, result)
    state.pending[uri] = nil
    if err then
      if generation == epoch and state.enabled then
        vim.notify(err.message, vim.log.levels.WARN, { title = client.name })
      end
      return
    end
    if result and type(result.rootUri) == 'string' then
      if generation ~= epoch then
        -- A fresh setup on the same client may already own this root. Adopt the
        -- old acknowledgement rather than stopping the new session by accident.
        local current = sessions[client]
        if current and current.enabled then
          current.roots[result.rootUri] = true
          current.roots_by_uri[uri] = result.rootUri
        else
          stop(client, result.rootUri)
        end
        return
      end
      if not state.enabled then
        stop(client, result.rootUri)
        return
      end
      state.roots[result.rootUri] = true
      state.roots_by_uri[uri] = result.rootUri
      -- Retain the server's root for PDF/log discovery without compiling Texquill.
      require('tex-tools.build').state(client).uri = result.rootUri
    end
  end, bufnr)
  if not accepted then
    state.pending[uri] = nil
  end
end

function M.set(enabled)
  local client, err = require('tex-tools.lsp.command_build').client()
  if not client then
    return false, err
  end
  if not supports(client, 'latex.watch.start') or not supports(client, 'latex.watch.stop') then
    return false, 'Build server does not advertise project watch commands'
  end
  local state = session(client)
  if enabled == nil then
    enabled = not state.enabled
  end
  state.enabled = enabled
  if enabled then
    -- Start only sources still attached, including buffers opened while disabled.
    for bufnr in pairs(client.attached_buffers or {}) do
      if vim.api.nvim_buf_is_valid(bufnr) then
        M.attach(client, bufnr)
      end
    end
  else
    for root in pairs(state.roots) do
      stop(client, root)
    end
    state.roots = {}
  end
  return true, enabled
end

function M.dispose()
  epoch = epoch + 1
  pcall(vim.api.nvim_del_augroup_by_name, 'TexToolsProjectWatch')
  for client, state in pairs(sessions) do
    for root in pairs(state.roots) do
      if not client:is_stopped() then
        stop(client, root)
      end
    end
  end
  sessions = setmetatable({}, { __mode = 'k' })
end

function M.setup()
  M.dispose()
  if not require('tex-tools.config').options.build.watch then
    return
  end
  local group = vim.api.nvim_create_augroup('TexToolsProjectWatch', { clear = true })
  vim.api.nvim_create_autocmd({ 'LspAttach', 'BufWritePost' }, {
    group = group,
    callback = function(event)
      for _, client in ipairs(vim.lsp.get_clients({ bufnr = event.buf })) do
        M.attach(client, event.buf)
      end
    end,
  })
  for _, client in ipairs(vim.lsp.get_clients({ name = require('tex-tools.config').options.build.lsp })) do
    for bufnr in pairs(client.attached_buffers or {}) do
      M.attach(client, bufnr)
    end
  end
end
return M
