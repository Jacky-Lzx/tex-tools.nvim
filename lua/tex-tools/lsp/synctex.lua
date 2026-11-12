local M = {}
local function notify(message, level)
  vim.notify(message, level, { title = 'tex-tools' })
end

function M.client(bufnr)
  local name = require('tex-tools.config').options.synctex.lsp
  local client = vim.lsp.get_clients({ bufnr = bufnr or vim.api.nvim_get_current_buf(), name = name })[1]
  if not client or not client.initialized then
    return nil, 'No initialized SyncTeX client: ' .. tostring(name)
  end
  return client
end

local pending_forward = {}

function M.forward_search()
  local bufnr = vim.api.nvim_get_current_buf()
  local uri = vim.uri_from_bufnr(bufnr)
  local err = 'SyncTeX requires a named TeX buffer'
  if vim.api.nvim_buf_get_name(bufnr) == '' or vim.api.nvim_buf_get_name(bufnr):match('^%w+://') then
    uri = nil
  end
  if not uri then
    return false, err
  end
  -- Capture the source position now, even if LspAttach has not happened yet.
  local params = vim.lsp.util.make_position_params(0, 'utf-16')
  local position = { uri = uri, position = params.position }
  local lsp = require('tex-tools.lsp')
  local function ready_client()
    for _, client in
      ipairs(vim.lsp.get_clients({ bufnr = bufnr, name = require('tex-tools.config').options.synctex.lsp }))
    do
      if client.initialized then
        return client
      end
    end
  end
  local function send(client, target)
    return lsp.execute(client, 'latex.forwardSearch', { target }, function(error, result)
      if error then
        notify(error.message or tostring(error), vim.log.levels.ERROR)
        return
      end
      local ok, message = require('tex-tools.viewer').show_location(client, result, target)
      if not ok then
        notify(message, vim.log.levels.WARN)
      end
    end, bufnr)
  end
  local client = ready_client()
  if client then
    if pending_forward[bufnr] then
      pending_forward[bufnr].cancel()
    end
    return send(client, position)
  end
  if pending_forward[bufnr] then
    pending_forward[bufnr].position = position
    return true
  end
  local request = { position = position }
  pending_forward[bufnr] = request
  request.cancel = function()
    pending_forward[bufnr] = nil
    vim.api.nvim_del_autocmd(request.autocmd)
  end
  request.autocmd = vim.api.nvim_create_autocmd({ 'LspAttach', 'BufWipeout' }, {
    buffer = bufnr,
    callback = function(event)
      if event.event == 'BufWipeout' or not require('tex-tools.config').options.synctex.lsp then
        request.cancel()
        return
      end
      local attached_client = ready_client()
      if attached_client then
        request.cancel()
        local ok, message = send(attached_client, request.position)
        if not ok then
          notify(message, vim.log.levels.ERROR)
        end
      end
    end,
  })
  vim.defer_fn(function()
    if pending_forward[bufnr] == request then
      request.cancel()
      notify('SyncTeX client did not attach; forward search was cancelled', vim.log.levels.WARN)
    end
  end, 10000)
  return true
end

function M.inverse_search(page, x, y, context)
  if
    type(page) ~= 'number'
    or page < 1
    or page >= math.huge
    or page % 1 ~= 0
    or type(x) ~= 'number'
    or not (x >= 0 and x < math.huge)
    or type(y) ~= 'number'
    or not (y >= 0 and y < math.huge)
  then
    return false, 'Use a positive integer page and finite nonnegative PDF coordinates'
  end
  local revision
  if context then
    context.inverse_revision = (context.inverse_revision or 0) + 1
    revision = context.inverse_revision
  end
  local function same_uri(a, b)
    if type(a) ~= 'string' or type(b) ~= 'string' then
      return false
    end
    local function canonical(uri)
      local file = vim.uri_to_fname(uri)
      return vim.uv.fs_realpath(file) or vim.fs.normalize(file)
    end
    return canonical(a) == canonical(b)
  end
  local function callback(err, result)
    if
      context
      and (
        context.cancelled
        or context.inverse_revision ~= revision
        or not vim.api.nvim_buf_is_loaded(context.bufnr)
        or vim.uri_from_bufnr(context.bufnr) ~= context.source_uri
        or (context.client.is_stopped and context.client:is_stopped())
      )
    then
      return
    end
    if err then
      notify(err.message or tostring(err), vim.log.levels.ERROR)
    elseif
      context
      and (
        type(result) ~= 'table'
        or not same_uri(result.pdfUri, context.pdf_uri)
        or not same_uri(result.rootUri, context.uri)
      )
    then
      notify('Pagewing reverse-search result belongs to a different PDF/project', vim.log.levels.WARN)
    elseif type(result) == 'table' and result.locations and result.locations[1] then
      local location = result.locations[1]
      local ok, message = pcall(vim.lsp.util.show_document, location, 'utf-16', { focus = true })
      if not ok and tostring(message):find('E348', 1, true) then
        -- Neovim 0.12's tagstack update fails when the current buffer has no word.
        local target = vim.uri_to_bufnr(location.uri)
        vim.fn.bufload(target)
        vim.api.nvim_win_set_buf(0, target)
        local pos = location.range.start
        local line = vim.api.nvim_buf_get_lines(target, pos.line, pos.line + 1, false)[1] or ''
        vim.api.nvim_win_set_cursor(0, { pos.line + 1, vim.str_byteindex(line, 'utf-16', pos.character, false) })
        vim.cmd('normal! zv')
      elseif not ok then
        notify(tostring(message), vim.log.levels.ERROR)
      end
    else
      notify('No source location returned by SyncTeX server', vim.log.levels.WARN)
    end
  end
  local argument = { uri = context and context.uri or vim.uri_from_bufnr(0), page = page, x = x, y = y }
  if context then
    return require('tex-tools.lsp').execute(
      context.client,
      'latex.inverseSearch',
      { argument },
      callback,
      context.bufnr
    )
  end
  return false, 'No source session owns this PDF'
end

return M
