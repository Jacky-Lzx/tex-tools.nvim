local M = {}
local record_path, registered_server, token
local pending, stopping = false, false
local generation = 0
local active = vim.uv.hrtime()
local pdf_contexts = {}
local restoring = {}

function M.directory()
  return vim.fs.joinpath(vim.fn.stdpath('cache'), 'tex-tools', 'inverse-search')
end

local function canonical(path)
  return vim.uv.fs_realpath(path) or vim.fs.normalize(vim.fs.abspath(path), { expand_env = false })
end

function M.unregister()
  if record_path then
    vim.uv.fs_unlink(record_path)
  end
  record_path, registered_server, token = nil, nil, nil
  for _, context in pairs(pdf_contexts) do
    context.cancelled = true
  end
  pdf_contexts = {}
  restoring = {}
end

function M.register_pdf(pdf, client, root_uri, bufnr)
  if
    (client.name ~= 'texquill' and client.name ~= require('tex-tools.config').options.synctex.lsp)
    or not vim.api.nvim_buf_is_valid(bufnr)
  then
    return false, 'Pagewing needs an attached SyncTeX source buffer'
  end
  local server, err = M.register()
  if not server then
    return false, err
  end
  local previous = pdf_contexts[canonical(pdf)]
  if previous then
    previous.cancelled = true
  end
  pdf_contexts[canonical(pdf)] = {
    client = client,
    uri = root_uri,
    pdf_uri = vim.uri_from_fname(canonical(pdf)),
    bufnr = bufnr,
    source_uri = vim.uri_from_bufnr(bufnr),
  }
  active = vim.uv.hrtime()
  return true
end

local function pdf_context(file)
  local context = pdf_contexts[canonical(file)]
  if
    not context
    or not vim.api.nvim_buf_is_loaded(context.bufnr)
    or vim.uri_from_bufnr(context.bufnr) ~= context.source_uri
    or (context.client.is_stopped and context.client:is_stopped())
    or (context.client.attached_buffers and not context.client.attached_buffers[context.bufnr])
  then
    return nil
  end
  return context
end

function M.score_pdf(file, expected_token)
  if token and token == expected_token and pdf_context(file) then
    return { priority = 2, depth = 0, active = active }
  end
end

function M.search_pdf(file, page, x, y, expected_token)
  if not M.score_pdf(file, expected_token) then
    return false, 'No active source session owns this PDF'
  end
  local context = pdf_context(file)
  if context.client.name == require('tex-tools.config').options.synctex.lsp then
    return require('tex-tools.lsp.synctex').inverse_search(page, x, y, context)
  end
  if require('tex-tools.lsp').backend() ~= 'texquill' then
    return false, 'Pagewing coordinate queries require texquill'
  end
  return require('tex-tools.lsp.texquill').inverse_search(page, x, y, pdf_context(file))
end

function M.register()
  if stopping then
    return nil, 'Neovim is exiting'
  end
  local server = vim.v.servername
  if server == '' then
    local ok, result = pcall(vim.fn.serverstart)
    if not ok or result == '' then
      return nil, 'Could not start a Neovim RPC server: ' .. tostring(result)
    end
    server = result
  end
  if record_path and registered_server == server and vim.uv.fs_stat(record_path) then
    return server
  end
  M.unregister()
  local directory = M.directory()
  local ok, err = pcall(vim.fn.mkdir, directory, 'p', 448)
  if not ok then
    return nil, tostring(err)
  end
  token = tostring(vim.fn.getpid()) .. '-' .. tostring(vim.uv.hrtime())
  local path = vim.fs.joinpath(directory, vim.fn.sha256(server .. ':' .. vim.fn.getpid()) .. '.json')
  local temporary = path .. '.' .. vim.fn.getpid() .. '.tmp'
  local fd
  fd, err = vim.uv.fs_open(temporary, 'w', 384)
  if not fd then
    return nil, err
  end
  local data = vim.json.encode({ server = server, pid = vim.fn.getpid(), token = token })
  local written
  written, err = vim.uv.fs_write(fd, data, 0)
  vim.uv.fs_close(fd)
  if written ~= #data then
    vim.uv.fs_unlink(temporary)
    return nil, err or 'Could not write the inverse-search session record'
  end
  ok, err = vim.uv.fs_rename(temporary, path)
  if not ok then
    vim.uv.fs_unlink(temporary)
    return nil, err
  end
  record_path, registered_server = path, server
  local group = vim.api.nvim_create_augroup('TexToolsInverseSession', { clear = true })
  vim.api.nvim_create_autocmd('VimLeavePre', {
    group = group,
    callback = function()
      stopping = true
      M.unregister()
    end,
  })
  return server
end

-- Resolve artifact paths through the active server without opening/moving a viewer.
function M.restore(bufnr)
  local options = require('tex-tools.config').options
  if stopping or options.viewer.method ~= 'pagewing' then
    return
  end
  local name = options.synctex.lsp or (options.lsp == 'texquill' and 'texquill')
  if not name then
    return
  end
  local client = vim.lsp.get_clients({ bufnr = bufnr, name = name })[1]
  if not client or not client.initialized then
    return
  end
  if not M.register() then
    return
  end
  local uri = vim.uri_from_bufnr(bufnr)
  for pdf, context in pairs(pdf_contexts) do
    if context.client == client and context.source_uri == uri and pdf_context(pdf) then
      return
    end
  end
  local request = restoring[bufnr]
  if request and request.client == client and request.uri == uri then
    return
  end
  request = { client = client, uri = uri }
  restoring[bufnr] = request
  local version = generation
  local accepted = require('tex-tools.lsp').execute(client, 'latex.forwardSearch', {
    { uri = uri, position = { line = 0, character = 0 } },
  }, function(err, result)
    if restoring[bufnr] ~= request then
      return
    end
    restoring[bufnr] = nil
    if
      err
      or stopping
      or version ~= generation
      or not vim.api.nvim_buf_is_loaded(bufnr)
      or vim.uri_from_bufnr(bufnr) ~= uri
      or (client.is_stopped and client:is_stopped())
      or not vim.tbl_contains(vim.lsp.get_clients({ bufnr = bufnr, name = name }), client)
      or type(result) ~= 'table'
      or type(result.rootUri) ~= 'string'
      or not result.rootUri:match('^file:')
      or type(result.pdfUri) ~= 'string'
      or not result.pdfUri:match('^file:')
    then
      return
    end
    local pdf = vim.uri_to_fname(result.pdfUri)
    -- A manual forward search may have registered a newer context meanwhile.
    if not pdf_context(pdf) then
      M.register_pdf(pdf, client, result.rootUri, bufnr)
    end
  end, bufnr)
  if not accepted and restoring[bufnr] == request then
    restoring[bufnr] = nil
  end
end

function M.track(bufnr)
  bufnr = bufnr == 0 and vim.api.nvim_get_current_buf() or bufnr
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local name, ft = vim.api.nvim_buf_get_name(bufnr), vim.bo[bufnr].filetype
  if (ft ~= 'tex' and ft ~= 'plaintex') or name == '' or name:match('^%w+://') then
    return
  end
  M.restore(bufnr)
  active = vim.uv.hrtime()
  if pending then
    return
  end
  pending = true
  local version = generation
  vim.schedule(function()
    if version ~= generation then
      return
    end
    pending = false
    if stopping then
      return
    end
    -- One record per process; no project lists or per-buffer disk writes.
    if not record_path or registered_server ~= vim.v.servername then
      local server, err = M.register()
      if not server then
        vim.notify(
          'Inverse search registration failed: ' .. tostring(err),
          vim.log.levels.WARN,
          { title = 'tex-tools' }
        )
      end
    end
  end)
end

-- Query live editor state without loading files or moving the cursor.
function M.score(file, expected_token)
  if not token or expected_token ~= token then
    return nil
  end
  file = canonical(file)
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) then
      local name = vim.api.nvim_buf_get_name(bufnr)
      if name ~= '' and not name:match('^%w+://') and canonical(name) == file then
        return { priority = 2, depth = 0, active = active }
      end
    end
  end
  local depth = 0
  if package.loaded['vim.lsp'] then
    local function consider(root)
      if type(root) ~= 'string' or root == '' then
        return
      end
      root = canonical(root):gsub('/+$', '')
      if file:sub(1, #root + 1) == root .. '/' then
        depth = math.max(depth, #root)
      end
    end
    for _, client in ipairs(vim.lsp.get_clients({ name = 'texlab' })) do
      consider((client.config or {}).root_dir)
      for _, folder in ipairs(client.workspace_folders or {}) do
        consider(vim.uri_to_fname(folder.uri))
      end
    end
  end
  return depth > 0 and { priority = 1, depth = depth, active = active } or nil
end

function M.dispose()
  generation = generation + 1
  pending = false
  M.unregister()
  pcall(vim.api.nvim_del_augroup_by_name, 'TexToolsInverseSession')
end

return M
