vim.opt.rtp:prepend(vim.fn.getcwd())
local edit = require('tex-tools.edit')
local applied, opts, answer
local original, previous = vim.ui.input, package.loaded['input-tools']
local function eq(a, b)
  assert(vim.deep_equal(a, b), vim.inspect({ actual = a, expected = b }))
end
local buf = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'source' })
package.loaded['input-tools'] = {
  input = function(options, callback)
    opts, answer = options, callback
  end,
}
local function apply(value)
  applied = value
  return true
end
edit.with_environment_name(buf, nil, 'equation*', apply)
eq(opts.default, { { text = 'equation*', selected = true } })
eq(opts.vim_mode, true)
eq(opts.position, 'cursor')
answer('align')
eq(applied, 'align')
edit.with_command_name(buf, nil, 'textbf', apply)
eq(opts.default, { { text = 'textbf', selected = true } })
answer(nil)
eq(applied, 'align')
edit.with_environment_name(buf, nil, 'equation', apply)
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'changed' })
answer('stale')
eq(applied, 'align')
package.loaded['input-tools'] = {}
vim.ui.input = function(options, callback)
  opts = options
  callback(nil)
end
edit.with_environment_name(buf, nil, 'equation', apply)
eq(opts.default, 'equation')
eq(opts.vim_mode, nil)
package.loaded['input-tools'] = {
  input = function()
    error('empty/programmatic names must not load the optional provider')
  end,
}
edit.with_environment_name(buf, nil, '', apply)
eq(opts.default, '')
eq(edit.with_environment_name(buf, 'align', 'equation', apply), true)
eq(applied, 'align')
vim.ui.input, package.loaded['input-tools'] = original, previous
print('input: selected defaults, string fallback, cancellation, stale guards and explicit names passed')
