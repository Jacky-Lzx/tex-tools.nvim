return function(h)
  local tex, config, lsp = require('tex-tools'), require('tex-tools.config'), require('tex-tools.lsp')
  local eq, test = h.eq, h.test
  local next_id = 45000
  local function check(name, fn)
    test('LSP backends: ' .. name, function()
      local get_clients, notify = vim.lsp.get_clients, vim.notify
      local ok, err = xpcall(function()
        config.setup({ lsp = 'texquill' })
        fn()
      end, debug.traceback)
      vim.lsp.get_clients, vim.notify = get_clients, notify
      local adapter = package.loaded['tex-tools.lsp.command_build']
      if adapter then
        adapter.dispose()
      end
      config.setup()
      if not ok then
        error(err)
      end
    end)
  end
  local function fixture(options)
    local bufnr = h.buffer('\\documentclass{article}\n\\begin{document}中文 text\\end{document}')
    next_id = next_id + 1
    local path = '/private/tmp/tex-tools-backend-' .. next_id .. '.tex'
    vim.api.nvim_buf_set_name(bufnr, path)
    vim.bo.modified = false
    local calls = {}
    local client = {
      id = next_id,
      name = 'texquill',
      initialized = true,
      offset_encoding = 'utf-16',
      handlers = {},
      config = { root_dir = '/private/tmp', init_options = options or {} },
      settings = {},
      server_capabilities = {
        executeCommandProvider = {
          commands = {
            'latex.build',
            'latex.cancelBuild',
            'latex.buildStatus',
            'latex.cleanAuxiliary',
            'latex.cleanArtifacts',
            'latex.forwardSearch',
            'latex.inverseSearch',
          },
        },
      },
      response = { status = 'idle', rootUri = vim.uri_from_fname(path) },
    }
    function client:request(method, params, callback, target)
      calls[#calls + 1] = { method = method, params = params, callback = callback, target = target }
      return not self.reject, #calls
    end
    function client:request_sync(method, params, _, target)
      calls[#calls + 1] = { method = method, params = params, target = target }
      if self.sync_error then
        return { err = { message = self.sync_error } }
      end
      return { result = vim.deepcopy(self.response) }
    end
    function client:notify(method, params)
      self.notification = { method = method, params = params }
      return not self.reject
    end
    vim.lsp.get_clients = function(filter)
      if not filter.name then
        return { { name = 'texlab' }, client }
      end
      return {}
    end
    vim.notify = function() end
    return client, calls, bufnr, path
  end

  check('automatic build status reads accepted settings without requests or handlers', function()
    local client, calls = fixture({ build = { onSave = true } })
    eq(true, tex.build_on_save_enabled())
    eq({}, calls)
    eq({}, client.handlers)
    client.settings = { latex = { build = { onSave = false } } }
    eq(false, tex.build_on_save_enabled())
    vim.lsp.get_clients = function()
      return {}
    end
    eq(nil, tex.build_on_save_enabled())
  end)

  check('selection accepts the texquill client without texlab fallback', function()
    local client = fixture()
    eq(client, lsp.client())
    config.setup()
    eq(nil, lsp.client())
    config.setup({ lsp = 'texquill' })
    client.name = 'other'
    local selected, err = lsp.client()
    eq(nil, selected)
    eq('No texquill client attached to this buffer', err)
    eq(false, pcall(config.setup, { lsp = 'unknown' }))
  end)

  check('failed setup preserves backend and profile schema', function()
    fixture()
    local fields = config.profile_fields
    eq(false, pcall(config.setup, { lsp = 'texlab', build = { profiles = { invalid = {} } } }))
    eq('texquill', lsp.backend())
    eq(fields, config.profile_fields)
  end)

  check('old texlab diagnostics listeners do not query the new backend', function()
    local client, calls = fixture()
    client.name, client.initialized = 'texlab', true
    eq(true, require('tex-tools.diagnostics').sync(client, vim.api.nvim_get_current_buf()))
    eq(0, #calls)
  end)

  check('build and cancellation use advertised latex commands', function()
    local client, calls, bufnr = fixture()
    eq(true, tex.build())
    eq('workspace/executeCommand', calls[1].method)
    eq({ command = 'latex.build', arguments = { vim.uri_from_bufnr(bufnr) } }, calls[1].params)
    eq(true, tex.cancel_build())
    eq('latex.cancelBuild', calls[2].params.command)
    eq({ vim.uri_from_bufnr(bufnr) }, calls[2].params.arguments)
    eq(true, tex.cancel_all_builds())
    eq({}, calls[3].params.arguments)
    client.reject = true
    eq(false, tex.build())
    client.reject = false
    client.server_capabilities.executeCommandProvider.commands = {}
    eq(false, tex.build())
    eq(4, #calls)
  end)

  check('unsaved buffers fail before sending commands', function()
    local _, calls = fixture()
    vim.api.nvim_buf_set_name(0, '')
    eq(false, tex.build())
    eq(false, tex.clean())
    eq(false, tex.forward_search())
    eq(0, #calls)
  end)

  check('status and artifact paths come from server including failures and idle', function()
    local client, calls = fixture()
    local status = assert(tex.build_status())
    eq('idle', status.phase)
    eq('latex.buildStatus', calls[1].params.command)
    local info = assert(tex.project_info())
    eq(nil, info.pdf_file)
    eq(false, tex.view())
    eq(false, tex.build_log())
    client.response = {
      status = 'success',
      rootUri = 'file:///private/tmp/server-root.tex',
      pdfUri = 'file:///private/tmp/final/custom.pdf',
      logUri = 'file:///private/tmp/aux/custom.log',
      executable = 'xelatex',
      durationMs = 250,
      stale = false,
    }
    status = assert(tex.build_status())
    eq('success', status.phase)
    eq(0.25, status.elapsed)
    eq('xelatex', status.compiler)
    status.phase = 'caller mutation'
    eq('success', tex.build_status().phase)
    info = assert(tex.project_info())
    eq('/private/tmp/server-root.tex', info.main_file)
    eq('/private/tmp/final/custom.pdf', info.pdf_file)
    eq('/private/tmp/aux/custom.log', info.log_file)
    eq('texquill', info.artifact_source)
    client.sync_error = 'ambiguous root'
    local value, err = tex.build_status()
    eq(nil, value)
    eq('ambiguous root', err)
  end)

  check('configuration preserves init options and wrapped settings with rollback', function()
    local client = fixture({ build = { executable = 'xelatex', onSave = true }, diagnostics = { enabled = false } })
    client.settings = { latex = { formatting = { formatter = 'latexindent' } }, unrelated = { retained = true } }
    eq({ true, false }, { tex.build_on_save(false) })
    eq('xelatex', client.settings.latex.build.executable)
    eq(false, client.settings.latex.diagnostics.enabled)
    eq('latexindent', client.settings.latex.formatting.formatter)
    eq(true, client.settings.unrelated.retained)
    local previous = vim.deepcopy(client.settings)
    client.reject = true
    eq(false, tex.build_on_save(true))
    eq(previous, client.settings)
    client.reject = false
    eq(true, tex.build_on_save())
    eq(true, client.settings.latex.build.onSave)
    local ok, main = tex.main_file('selected.tex')
    eq(true, ok)
    eq(vim.uri_to_fname(client.response.rootUri), main)
    eq('selected.tex', client.settings.latex.build.rootFile)
    eq(true, tex.main_file(false))
    eq(vim.NIL, client.settings.latex.build.rootFile)
  end)

  check('native compiler profiles replace only native fields', function()
    local client = fixture({ build = { timeoutSeconds = 77, onSave = true, engine = 'xelatex' } })
    config.setup({
      lsp = 'texquill',
      build = {
        profiles = {
          direct = { executable = 'xelatex', arguments = { '%f' }, outputDirectory = 'output' },
          latexmk = { executable = 'latexmk' },
        },
      },
    })
    local ok, snapshot = tex.compiler('direct')
    eq(true, ok)
    eq('direct', snapshot.profile)
    eq({ '%f' }, client.settings.build.arguments)
    eq('output', client.settings.build.outputDirectory)
    eq(vim.NIL, client.settings.build.engine)
    eq(nil, client.settings.texlab)
    eq(77, client.settings.build.timeoutSeconds)
    eq(true, client.settings.build.onSave)
    eq(true, tex.compiler('toggle'))
    local _, current = tex.compiler()
    eq('latexmk', current.profile)
  end)

  check('clean delegates all artifact safety and result errors to server', function()
    local _, calls = fixture()
    eq(true, tex.clean())
    eq('latex.cleanAuxiliary', calls[1].params.command)
    eq(true, tex.clean(true))
    eq('latex.cleanArtifacts', calls[2].params.command)
    local messages = {}
    vim.notify = function(message, level)
      messages[#messages + 1] = { message, level }
    end
    calls[2].callback(nil, { errors = { 'permission denied' } })
    eq(vim.log.levels.WARN, messages[1][2])
    calls[1].callback({ message = 'active build' })
    eq('active build', messages[2][1])
  end)

  check('build notifications preserve handlers and native progress', function()
    local client = fixture()
    local seen = 0
    client.handlers['latex/buildFinished'] = function()
      seen = seen + 1
    end
    local progress = vim.lsp.handlers['$/progress']
    eq(client, lsp.client())
    local wrapper = client.handlers['latex/buildFinished']
    eq(client, lsp.client())
    eq(wrapper, client.handlers['latex/buildFinished'])
    client.handlers['latex/buildStarted'](nil, { rootUri = client.response.rootUri })
    wrapper(nil, { status = 'success', output = 'compiler output\n' })
    eq(1, seen)
    eq({ 'compiler output' }, require('tex-tools.build').state(client).output_lines)
    eq(progress, vim.lsp.handlers['$/progress'])
    eq(nil, client.handlers['window/logMessage'])
  end)

  check('forward search uses server coordinates and UTF-16 positions', function()
    local client, calls = fixture()
    vim.api.nvim_win_set_cursor(0, { 2, #'\\begin{document}中文 ' })
    local show = require('tex-tools.viewer').show_location
    local received
    require('tex-tools.viewer').show_location = function(source, result, position)
      eq(client, source)
      eq(calls[1].params.arguments[1], position)
      received = result
      return true
    end
    local ok, err = xpcall(function()
      eq(true, tex.forward_search())
      eq('latex.forwardSearch', calls[1].params.command)
      eq({ line = 1, character = #'\\begin{document}' + 3 }, calls[1].params.arguments[1].position)
      local result = { pdfUri = 'file:///private/tmp/output.pdf', locations = { { page = 4, x = 25, y = 80 } } }
      calls[1].callback(nil, result)
      eq(result, received)
      eq(true, tex.inverse_search_position(4, 25, 80))
      eq('latex.inverseSearch', calls[2].params.command)
      eq(4, calls[2].params.arguments[1].page)
      eq(false, tex.inverse_search_position(0, 25, 80))
      eq(false, tex.inverse_search_position(4, 0 / 0, 80))
      eq(2, #calls)
    end, debug.traceback)
    require('tex-tools.viewer').show_location = show
    if not ok then
      error(err)
    end
  end)

  check('Skim opens before positioning the returned PDF coordinates', function()
    local client = fixture()
    config.setup({ lsp = 'texquill', viewer = { method = 'skim' } })
    local system, executable = vim.system, vim.fn.executable
    local calls = {}
    vim.fn.executable = function()
      return 1
    end
    vim.system = function(command, _, callback)
      calls[#calls + 1] = command
      callback({ code = 0 })
      return {}
    end
    local ok, err = xpcall(function()
      eq(
        true,
        require('tex-tools.viewer').show_location(client, {
          pdfUri = 'file:///private/tmp/quoted%20%22%24%28.pdf',
          locations = { { page = 7, x = 12.5, y = 81.25 } },
        })
      )
      assert(vim.wait(1000, function()
        return #calls == 2
      end))
      eq({ 'open', '-a', 'Skim', '/private/tmp/quoted "$(.pdf' }, calls[1])
      local argv = calls[2]
      eq('osascript', argv[1])
      eq('/private/tmp/quoted "$(.pdf', argv[4])
      eq({ '7', '12.5', '81.25', '', '1', 'true' }, vim.list_slice(argv, 5))
    end, debug.traceback)
    vim.system, vim.fn.executable = system, executable
    if not ok then
      error(err)
    end
  end)

  check('outline consumes symbols and include links in source order', function()
    local client, calls, bufnr = fixture()
    local root = vim.uri_from_bufnr(bufnr)
    local child = 'file:///private/tmp/chapter.tex'
    function client:request_sync(method, params)
      calls[#calls + 1] = { method = method, params = params }
      if method == 'workspace/executeCommand' then
        return { result = { status = 'idle', rootUri = root } }
      end
      if method == 'textDocument/documentSymbol' then
        return {
          result = params.textDocument.uri == root and {
            {
              name = 'Root',
              kind = 3,
              detail = 'section',
              selectionRange = { start = { line = 0, character = 0 } },
            },
            { name = 'label', kind = 20, selectionRange = { start = { line = 0, character = 1 } } },
            {
              name = 'Last',
              kind = 3,
              detail = 'section',
              selectionRange = { start = { line = 1, character = 0 } },
            },
          } or {
            {
              name = 'Child',
              kind = 3,
              detail = 'subsection',
              selectionRange = { start = { line = 0, character = 0 } },
            },
          },
        }
      end
      return {
        result = params.textDocument.uri == root and {
          { target = child, range = { start = { line = 0, character = 4 } } },
        } or {},
      }
    end
    local snapshot = assert(tex.outline_entries({ project = true }))
    eq(
      { 'Root', 'Child', 'Last' },
      vim.tbl_map(function(entry)
        return entry.title
      end, snapshot.entries)
    )
    eq('/private/tmp/chapter.tex', snapshot.entries[2].path)
    eq('utf-16', snapshot.entries[2].encoding)
    eq(
      { 'Child' },
      vim.tbl_map(function(entry)
        return entry.title
      end, tex.outline_entries({ project = true, query = 'child' }).entries)
    )
  end)
  check('separate build client preserves semantic routing and coalesces saves', function()
    config.setup({ lsp = 'texquill', build = { lsp = 'latex_lsp_human', on_save = true } })
    local semantic, semantic_calls, bufnr = fixture()
    local calls = {}
    local human = {
      id = semantic.id + 100000,
      name = 'latex_lsp_human',
      config = {},
      server_capabilities = { executeCommandProvider = { commands = { 'latex.build' } } },
    }
    function human:request(method, params, callback, target)
      calls[#calls + 1] = { method = method, params = params, callback = callback, target = target }
      return true, #calls
    end
    vim.lsp.get_clients = function(filter)
      if filter.name == 'latex_lsp_human' then
        return { human }
      end
      if filter.name then
        return {}
      end
      return { semantic }
    end
    local adapter = require('tex-tools.lsp.command_build')
    adapter.setup()
    eq(semantic, lsp.client())
    eq(human, lsp.build_client())
    eq(true, tex.build_on_save_enabled(bufnr))
    eq(true, tex.build())
    eq(0, #semantic_calls)
    eq({ command = 'latex.build', arguments = { vim.uri_from_bufnr(bufnr) } }, calls[1].params)
    eq('requested', tex.build_status().phase)
    eq(false, tex.cancel_build())
    eq(false, tex.clean())
    eq(false, tex.compiler('xelatex'))
    vim.api.nvim_exec_autocmds('BufWritePost', { buffer = bufnr })
    vim.api.nvim_exec_autocmds('BufWritePost', { buffer = bufnr })
    eq(1, #calls)
    calls[1].callback(nil, { status = 'success', message = 'done', output = 'compiler output\n' })
    assert(
      vim.wait(1000, function()
        return #calls == 2
      end, 10),
      'pending saves did not coalesce'
    )
    calls[2].callback(nil, { status = 'success', message = 'done', output = 'latest output\n' })
    eq('succeeded', tex.build_status().phase)
    eq({ 'latest output' }, require('tex-tools.build').state(human).output_lines)
    local ok, enabled = tex.build_on_save(false)
    eq(true, ok)
    eq(false, enabled)
    vim.api.nvim_exec_autocmds('BufWritePost', { buffer = bufnr })
    eq(2, #calls)
    eq(0, #semantic_calls)
    local resolver = require('tex-tools.latexmk')
    local original_resolve = resolver.resolve
    resolver.resolve = function(options, cwd, main)
      eq(vim.api.nvim_buf_get_name(bufnr), main)
      return { pdf_dir = '/private/tmp/output', aux_dir = '/private/tmp/aux', stem = 'main' }
    end
    local resolved, info = pcall(adapter.project_info, { main_file = vim.api.nvim_buf_get_name(bufnr) }, bufnr)
    resolver.resolve = original_resolve
    assert(resolved, info)
    eq('/private/tmp/output/main.pdf', info.pdf_file)
    -- A server may resolve a different main document from the requested child.
    eq(true, tex.build())
    calls[3].callback(
      nil,
      { status = 'success', message = 'done', output = 'root build', rootUri = 'file:///private/tmp/resolved-main.tex' }
    )
    eq('file:///private/tmp/resolved-main.tex', require('tex-tools.build').state(human).uri)
    eq('/private/tmp/aux/main.log', info.log_file)
    eq('latex_lsp_human', info.artifact_source)
    local opened, output_buffer = tex.build_output()
    eq(true, opened)
    assert(vim.wait(1000, function()
      return vim.api.nvim_buf_get_lines(output_buffer, 0, -1, false)[1] == 'root build'
    end, 10))
    vim.api.nvim_set_current_buf(bufnr)
    adapter.dispose()
    vim.b[bufnr].tex_tools_build_on_save = nil
  end)
  check('server watches coalesce attachment, stop pending starts and never send save builds', function()
    config.setup({ lsp = 'texquill', build = { lsp = 'latex_lsp_human', watch = true } })
    local semantic, semantic_calls, bufnr = fixture()
    local path = vim.api.nvim_buf_get_name(bufnr)
    vim.fn.writefile({ 'source' }, path)
    local calls = {}
    local human = {
      id = semantic.id + 100000,
      name = 'latex_lsp_human',
      attached_buffers = { [bufnr] = true },
      server_capabilities = {
        executeCommandProvider = {
          commands = { 'latex.build', 'latex.watch.start', 'latex.watch.stop' },
        },
      },
      is_stopped = function()
        return false
      end,
    }
    function human:request(method, params, callback)
      calls[#calls + 1] = { params = params, callback = callback }
      return true, #calls
    end
    vim.lsp.get_clients = function(filter)
      if filter.name == 'latex_lsp_human' then
        return { human }
      end
      return { semantic, human }
    end
    local adapter = require('tex-tools.lsp.command_build')
    adapter.setup() -- Includes buffers attached before plugin setup.
    eq(1, #calls)
    eq('latex.watch.start', calls[1].params.command)
    vim.api.nvim_exec_autocmds('BufWritePost', { buffer = bufnr })
    eq(1, #calls) -- Start request still pending; no explicit save build.
    eq({ true, false }, { tex.build_on_save(false) })
    calls[1].callback(nil, { rootUri = 'file:///private/tmp/main.tex', watching = true })
    eq('latex.watch.stop', calls[2].params.command)
    eq(false, tex.build_on_save_enabled(bufnr))
    vim.api.nvim_exec_autocmds('BufWritePost', { buffer = bufnr })
    eq(2, #calls)
    eq({ true, true }, { tex.build_on_save(true) })
    eq('latex.watch.start', calls[3].params.command)
    calls[3].callback(nil, { rootUri = 'file:///private/tmp/main.tex', watching = true })
    vim.api.nvim_exec_autocmds('BufWritePost', { buffer = bufnr })
    eq(3, #calls)
    eq('file:///private/tmp/main.tex', require('tex-tools.build').state(human).uri)
    eq(0, #semantic_calls)
    adapter.dispose()
    eq('latex.watch.stop', calls[4].params.command)
    adapter.setup()
    adapter.setup() -- Reconfiguration while the previous start is still pending.
    eq(6, #calls)
    calls[5].callback(nil, { rootUri = 'file:///private/tmp/main.tex', watching = true })
    eq(6, #calls) -- An old acknowledgement must not stop the new watch.
    calls[6].callback(nil, { rootUri = 'file:///private/tmp/main.tex', watching = true })
    adapter.dispose()
    eq('latex.watch.stop', calls[7].params.command)
    adapter.setup()
    adapter.dispose()
    calls[8].callback(nil, { rootUri = 'file:///private/tmp/main.tex', watching = true })
    eq('latex.watch.stop', calls[9].params.command)
    vim.fn.delete(path)
  end)
end
