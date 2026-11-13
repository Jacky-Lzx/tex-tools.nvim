local M = {}

local image_defaults = { enabled = true, delay = 100, max_lines = 64, max_bytes = 16 * 1024, layout = {} }

local defaults = {
  lsp = 'texlab',
  synctex = { lsp = false },
  auto_preview = true,
  mappings = false,
  overwrite_mappings = false,
  smart_enter = false,
  conceal = false,
  viewer = { method = 'auto', executable = false, args = {}, focus = true },
  build = { lsp = false, watch = false, on_save = false, output_lines = 2000, main_file = false, profiles = {} },
  -- Additional math environments defined by your document class or packages.
  math_environments = {},
  formula_preview = false,
  image_preview = vim.deepcopy(image_defaults),
}

M.options = vim.deepcopy(defaults)

local texlab_fields = { 'executable', 'args', 'auxDirectory', 'logDirectory', 'pdfDirectory', 'filename' }
local texquill_fields =
  { 'executable', 'arguments', 'engine', 'outputDirectory', 'auxiliaryDirectory', 'finalOutputDirectory', 'jobName' }
M.profile_fields = texlab_fields

local function validate_profiles(profiles, fields)
  vim.validate('build.profiles', profiles, 'table')
  for name, profile in pairs(profiles) do
    assert(
      type(name) == 'string' and name:match('^[%w_][%w_.-]*$') and name ~= 'toggle',
      'Compiler profile names must be identifiers other than toggle'
    )
    local key = 'build.profiles.' .. name
    vim.validate(key, profile, 'table')
    for field in pairs(profile) do
      assert(vim.tbl_contains(fields, field), 'Unknown compiler profile option: ' .. key .. '.' .. tostring(field))
    end
    vim.validate(key .. '.executable', profile.executable, 'string')
    assert(
      profile.executable ~= '' and not profile.executable:find('%z'),
      key .. '.executable must be a nonempty executable path'
    )
    local argkey = fields == texquill_fields and 'arguments' or 'args'
    local arguments = profile[argkey]
    vim.validate(key .. '.' .. argkey, arguments, 'table', argkey == 'arguments')
    assert(arguments == nil or vim.islist(arguments), key .. '.' .. argkey .. ' must be a list')
    for _, argument in ipairs(arguments or {}) do
      vim.validate(key .. '.' .. argkey .. ' entry', argument, 'string')
      assert(not argument:find('%z'), key .. '.' .. argkey .. ' must not contain NUL bytes')
    end
    for _, field in ipairs({
      'auxDirectory',
      'logDirectory',
      'pdfDirectory',
      'filename',
      'engine',
      'outputDirectory',
      'auxiliaryDirectory',
      'finalOutputDirectory',
      'jobName',
    }) do
      local value = profile[field]
      if value ~= nil then
        vim.validate(key .. '.' .. field, value, 'string')
        assert(value ~= '' and not value:find('%z'), key .. '.' .. field .. ' must be a nonempty path')
      end
    end
    if profile.filename then
      assert(
        not profile.filename:find('[/\\]') and profile.filename ~= '.' and profile.filename ~= '..',
        key .. '.filename must be a basename without directory components'
      )
    end
  end
end

local conceal_categories = {
  'accents',
  'ligatures',
  'cites',
  'refs',
  'fancy',
  'spacing',
  'math_bounds',
  'math_delimiters',
  'styles',
  'math_symbols',
}

local function formula_options(value)
  local options = vim.tbl_deep_extend('force', {
    enabled = false,
    delay = 100,
    latex = 'latex',
    dvipng = 'dvipng',
    density = 360,
    foreground = 'auto',
    preamble = '\\usepackage{amsmath,amssymb}',
    timeout = 5000,
    max_lines = 64,
    max_bytes = 16 * 1024,
    concurrency = 2,
    max_cache_entries = 128,
    max_cache_bytes = 128 * 1024 * 1024,
    cache = vim.fn.stdpath('cache') .. '/tex-tools/formulas',
    layout = {},
  }, type(value) == 'table' and value or { enabled = value == true })
  vim.validate('formula_preview.enabled', options.enabled, 'boolean')
  for _, field in ipairs({
    'delay',
    'density',
    'timeout',
    'max_lines',
    'max_bytes',
    'concurrency',
    'max_cache_entries',
    'max_cache_bytes',
  }) do
    local number = options[field]
    assert(
      type(number) == 'number' and number % 1 == 0 and number >= (field == 'delay' and 0 or 1),
      'formula_preview.'
        .. field
        .. ' must be '
        .. (field == 'delay' and 'a non-negative' or 'a positive')
        .. ' integer'
    )
  end
  for _, field in ipairs({ 'latex', 'dvipng', 'cache' }) do
    assert(
      type(options[field]) == 'string' and options[field] ~= '' and not options[field]:find('%z'),
      'formula_preview.' .. field .. ' must be a nonempty string without NUL'
    )
  end
  vim.validate('formula_preview.preamble', options.preamble, 'string')
  assert(
    options.foreground == 'auto' or type(options.foreground) == 'string' and options.foreground:match('^#%x%x%x%x%x%x$'),
    'formula_preview.foreground must be auto or #RRGGBB'
  )
  vim.validate('formula_preview.layout', options.layout, 'table')
  return options
end

function M.formula_options(overrides)
  return formula_options(vim.tbl_deep_extend('force', formula_options(M.options.formula_preview), overrides or {}))
end

function M.setup(opts)
  opts = opts or {}
  vim.validate('opts', opts, 'table')
  local options = vim.tbl_deep_extend('force', vim.deepcopy(defaults), opts)
  assert(vim.tbl_contains({ 'texlab', 'texquill' }, options.lsp), 'lsp must be texlab or texquill')
  local fields = options.lsp == 'texquill' and texquill_fields or texlab_fields
  vim.validate('mappings', options.mappings, 'boolean')
  vim.validate('overwrite_mappings', options.overwrite_mappings, 'boolean')
  vim.validate('smart_enter', options.smart_enter, 'boolean')
  vim.validate('synctex', options.synctex, 'table')
  assert(
    options.synctex.lsp == false or (type(options.synctex.lsp) == 'string' and options.synctex.lsp ~= ''),
    'synctex.lsp must be false or a client name'
  )
  vim.validate('build', options.build, 'table')
  assert(
    options.build.lsp == false or (type(options.build.lsp) == 'string' and options.build.lsp ~= ''),
    'build.lsp must be false or a client name'
  )
  vim.validate('build.watch', options.build.watch, 'boolean')
  assert(not options.build.watch or options.build.lsp, 'build.watch requires build.lsp')
  vim.validate('build.on_save', options.build.on_save, 'boolean')
  vim.validate('build.output_lines', options.build.output_lines, 'number')
  assert(
    options.build.output_lines >= 1 and options.build.output_lines % 1 == 0,
    'build.output_lines must be a positive integer'
  )
  assert(
    options.build.main_file == false or (type(options.build.main_file) == 'string' and options.build.main_file ~= ''),
    'build.main_file must be false or a nonempty path'
  )
  validate_profiles(options.build.profiles, fields)
  vim.validate('viewer', options.viewer, 'table')
  vim.validate('viewer.focus', options.viewer.focus, 'boolean')
  assert(
    vim.tbl_contains({ 'auto', 'skim', 'zathura', 'pagewing', 'generic' }, options.viewer.method),
    'Unknown viewer.method'
  )
  assert(
    options.viewer.executable == false
      or (
        type(options.viewer.executable) == 'string'
        and options.viewer.executable ~= ''
        and not options.viewer.executable:find('%z')
      ),
    'viewer.executable must be false or a nonempty executable path'
  )
  vim.validate('viewer.args', options.viewer.args, 'table')
  assert(vim.islist(options.viewer.args), 'viewer.args must be a list')
  for _, value in ipairs(options.viewer.args) do
    assert(type(value) == 'string' and not value:find('%z'), 'viewer.args entries must be strings without NUL bytes')
  end
  vim.validate('conceal', options.conceal, { 'boolean', 'table' })
  if options.conceal ~= false then
    local conceal = type(options.conceal) == 'table' and options.conceal or {}
    local normalized = { enabled = true, symbols = {}, max_line_length = 10000 }
    for _, category in ipairs(conceal_categories) do
      normalized[category] = true
    end
    for name, value in pairs(conceal) do
      assert(normalized[name] ~= nil, 'Unknown conceal option: ' .. tostring(name))
      if name == 'max_line_length' then
        vim.validate('conceal.max_line_length', value, 'number')
        assert(
          value >= 0 and value < math.huge and value % 1 == 0,
          'conceal.max_line_length must be a nonnegative integer'
        )
        normalized[name] = value
      elseif name == 'symbols' then
        vim.validate('conceal.symbols', value, 'table')
        for command, glyph in pairs(value) do
          assert(
            type(command) == 'string' and command:match('^[A-Za-z@]+$'),
            'conceal.symbols keys must be literal command names without a backslash'
          )
          assert(
            glyph == false or (type(glyph) == 'string' and not glyph:find('%c') and vim.fn.strchars(glyph) == 1),
            'conceal.symbols values must be one printable Unicode character or false'
          )
        end
      else
        vim.validate('conceal.' .. name, value, 'boolean')
      end
      normalized[name] = value
    end
    options.conceal = normalized.enabled and normalized or false
  end
  vim.validate('math_environments', options.math_environments, 'table')
  assert(vim.islist(options.math_environments), 'math_environments must be a list')
  for _, name in ipairs(options.math_environments) do
    vim.validate('math environment', name, 'string')
  end
  assert(
    type(options.formula_preview) == 'boolean' or type(options.formula_preview) == 'table',
    'formula_preview must be a boolean or table'
  )
  vim.validate('auto_preview', options.auto_preview, 'boolean')
  options.formula_preview = formula_options(options.formula_preview)
  assert(
    type(options.image_preview) == 'boolean' or type(options.image_preview) == 'table',
    'image_preview must be a boolean or table'
  )
  options.image_preview = vim.tbl_deep_extend(
    'force',
    vim.deepcopy(image_defaults),
    type(options.image_preview) == 'table' and options.image_preview or { enabled = options.image_preview }
  )
  vim.validate('image_preview.enabled', options.image_preview.enabled, 'boolean')
  vim.validate('image_preview.layout', options.image_preview.layout, 'table')
  for _, name in ipairs({ 'delay', 'max_lines', 'max_bytes' }) do
    local value = options.image_preview[name]
    assert(
      type(value) == 'number' and value % 1 == 0 and value >= (name == 'delay' and 0 or 1),
      'Invalid image_preview.' .. name
    )
  end
  local root = options.image_preview.root
  assert(
    root == nil or type(root) == 'string' or type(root) == 'function',
    'image_preview.root must be a string or function'
  )
  M.profile_fields, M.options = fields, options
end

return M
