-- Optional build-only route. Semantic LSP and viewer selection stay independent.
local M = {}
local saving, epoch = {}, 0
local tracked = setmetatable({}, { __mode = 'k' })

function M.enabled()
  return require('tex-tools.config').options.build.lsp ~= false
end

function M.client(bufnr)
  local name = require('tex-tools.config').options.build.lsp
  local client = vim.lsp.get_clients({ bufnr = bufnr or vim.api.nvim_get_current_buf(), name = name })[1]
  if not client then
    return nil, 'No ' .. tostring(name) .. ' build client attached'
  end
  return client
end

function M.on_save_enabled(bufnr)
  if require('tex-tools.config').options.build.watch then
    return require('tex-tools.lsp.project_watch').enabled(bufnr)
  end
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local value = vim.b[bufnr].tex_tools_build_on_save
  if value == nil then
    value = require('tex-tools.config').options.build.on_save
  end
  return value
end

function M.build(bufnr, automatic)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return false, 'Build buffer no longer exists'
  end
  local client, err = M.client(bufnr)
  if not client then
    return false, err
  end
  local provider = (client.server_capabilities or {}).executeCommandProvider or {}
  if not vim.tbl_contains(provider.commands or {}, 'latex.build') then
    return false, 'Build server does not advertise latex.build'
  end
  local file = vim.api.nvim_buf_get_name(bufnr)
  if file == '' or not file:lower():match('%.tex$') or file:match('^%w+://') then
    return false, 'Build requires a saved local .tex file'
  end
  local manager = require('tex-tools.build')
  local state = manager.state(client)
  tracked[client] = true
  if manager.active(client) then
    if automatic then
      state.pending_save = bufnr -- Coalesce saves; rebuild the latest disk contents afterward.
      return true
    end
    return false, 'A build is already running'
  end
  if not automatic and vim.bo[bufnr].modified then
    saving[bufnr] = true -- Manual build's save must not launch a second automatic build.
    local saved, message = pcall(vim.api.nvim_buf_call, bufnr, function()
      vim.cmd.update()
    end)
    saving[bufnr] = nil
    if not saved then
      return false, tostring(message)
    end
  end
  local generation = manager.begin(client, vim.uri_from_bufnr(bufnr))
  local current_epoch = epoch
  local accepted, request_id = client:request('workspace/executeCommand', {
    command = 'latex.build',
    arguments = { vim.uri_from_bufnr(bufnr) },
  }, function(error, result)
    if current_epoch ~= epoch then
      return
    end
    -- Root discovery belongs to the build server; retain its resolved target
    -- so artifact queries work when the request originated from a child file.
    if result and type(result.rootUri) == 'string' then
      state.uri = result.rootUri
    end
    local success = not error and result and result.status == 'success'
    local message = error and error.message or (result and result.message) or 'Build returned no result'
    manager.finish(client, generation, success and 0 or 1, not success and message or nil)
    if result and type(result.output) == 'string' then
      require('tex-tools.build_output').append(state, result.output)
    end
    vim.notify(message, success and vim.log.levels.INFO or vim.log.levels.WARN, { title = client.name })
    local pending = state.pending_save
    state.pending_save = nil
    if pending then
      vim.schedule(function()
        if current_epoch == epoch and vim.api.nvim_buf_is_valid(pending) and M.on_save_enabled(pending) then
          M.build(pending, true)
        end
      end)
    end
  end, bufnr)
  if not accepted then
    manager.finish(client, generation, 1, 'Build request rejected')
    return false, 'Build request rejected'
  end
  if manager.active(client) then
    state.request_id = request_id
  end
  return true, request_id
end

-- Texquill's buildStatus has no artifact URIs before its own first build.
-- Ask the selected external compiler for its layout instead of starting Texquill.
function M.project_info(info, bufnr)
  local client = M.client(bufnr)
  if not client then
    return info
  end
  local state = require('tex-tools.build').state(client)
  local target = state.uri and vim.uri_to_fname(state.uri)
  if not target or (target ~= info.main_file and vim.uv.fs_realpath(target) ~= vim.uv.fs_realpath(info.main_file)) then
    return info
  end
  local options = ((client.config or {}).init_options or {}).build or {}
  if vim.fs.basename(options.executable or 'latexmk'):gsub('%.exe$', '') ~= 'latexmk' then
    return info
  end
  local layout = require('tex-tools.latexmk').resolve(options, vim.fs.dirname(info.main_file), info.main_file)
  if not layout then
    return info
  end
  info.pdf_file = vim.fs.joinpath(layout.pdf_dir, layout.stem .. '.pdf')
  info.pdf_dir, info.pdf_name = layout.pdf_dir, layout.stem .. '.pdf'
  info.log_file = vim.fs.joinpath(layout.aux_dir, layout.stem .. '.log')
  info.log_dir = layout.aux_dir
  info.compiler, info.build = options.executable or 'latexmk', vim.deepcopy(options)
  info.artifact_source, info.status = client.name, state.phase
  return info
end

function M.build_status()
  local client, err = M.client()
  if not client then
    return nil, err
  end
  local state = require('tex-tools.build').state(client)
  local options = ((client.config or {}).init_options or {}).build or {}
  return {
    client_id = client.id,
    phase = state.phase,
    error = state.error,
    on_save = M.on_save_enabled(),
    compiler = options.executable or 'latexmk',
  }
end

function M.show_build_status()
  local status, err = M.build_status()
  if not status then
    return false, err
  end
  vim.notify(vim.inspect(status), vim.log.levels.INFO, { title = 'LaTeX build' })
  return true, status
end

function M.build_on_save(enabled)
  vim.validate('enabled', enabled, 'boolean', true)
  if require('tex-tools.config').options.build.watch then
    return require('tex-tools.lsp.project_watch').set(enabled)
  end
  if enabled == nil then
    enabled = not M.on_save_enabled()
  end
  vim.b.tex_tools_build_on_save = enabled
  return true, enabled
end

function M.cancel_build()
  return false, 'The selected build service does not provide build cancellation'
end
M.cancel_all_builds = M.cancel_build

function M.dispose()
  if package.loaded['tex-tools.lsp.project_watch'] then
    require('tex-tools.lsp.project_watch').dispose()
  end
  epoch = epoch + 1
  pcall(vim.api.nvim_del_augroup_by_name, 'TexToolsCommandBuild')
  for client in pairs(tracked) do
    local state = require('tex-tools.build').state(client)
    state.pending_save = nil
    state.phase = 'idle'
  end
  tracked = setmetatable({}, { __mode = 'k' })
end

function M.setup()
  M.dispose()
  if not M.enabled() then
    return
  end
  if require('tex-tools.config').options.build.watch then
    require('tex-tools.lsp.project_watch').setup()
    return
  end
  vim.api.nvim_create_autocmd('BufWritePost', {
    group = vim.api.nvim_create_augroup('TexToolsCommandBuild', { clear = true }),
    callback = function(event)
      if
        not saving[event.buf]
        and vim.tbl_contains({ 'tex', 'plaintex' }, vim.bo[event.buf].filetype)
        and M.on_save_enabled(event.buf)
      then
        local ok, err = M.build(event.buf, true)
        if not ok then
          vim.notify(err, vim.log.levels.WARN, { title = 'LaTeX build' })
        end
      end
    end,
  })
end
return M
