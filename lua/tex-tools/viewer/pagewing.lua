local M = {}

function M.show(viewer, client, result, location, source)
  local bufnr = source and source.uri and vim.uri_to_bufnr(source.uri) or vim.api.nvim_get_current_buf()
  if require('tex-tools.config').options.synctex.lsp then
    local err
    client, err = require('tex-tools.lsp.synctex').client(bufnr)
    if not client then
      return false, err
    end
  end
  if client.name ~= 'texquill' and client.name ~= require('tex-tools.config').options.synctex.lsp then
    return false, 'Pagewing coordinate integration requires a SyncTeX client'
  end
  if type(result.rootUri) ~= 'string' or type(result.pdfUri) ~= 'string' then
    return false, 'SyncTeX server did not return a root source and PDF'
  end
  local pdf = vim.uri_to_fname(result.pdfUri)
  local callback, err = require('tex-tools.viewer').callback('pagewing')
  if not callback then
    return false, err
  end
  local ok
  ok, err = require('tex-tools.inverse').register_pdf(pdf, client, result.rootUri, bufnr)
  if not ok then
    return false, err
  end
  local argv = { viewer.executable }
  vim.list_extend(argv, viewer.args)
  vim.list_extend(argv, { '--inverse-search-position', callback.shell_command })
  if not viewer.focus then
    argv[#argv + 1] = '--no-focus'
  end
  if location then
    -- Send the server's location verbatim. Pagewing owns page geometry and highlights.
    vim.list_extend(argv, { '--synctex-location', vim.json.encode(location) })
  end
  vim.list_extend(argv, { '--', pdf })
  return require('tex-tools.viewer').start(argv)
end

return M
