local kind = vim.lsp.protocol.SymbolKind
local headings = require('tex-tools.section').levels
local environments = {
  frame = true,
  block = true,
  alertblock = true,
  exampleblock = true,
  columns = true,
  column = true,
  figure = true,
  ['figure*'] = true,
  table = true,
  ['table*'] = true,
  theorem = true,
  lemma = true,
  proof = true,
  definition = true,
  example = true,
  corollary = true,
}
local lists = { itemize = true, enumerate = true, description = true }

local function is_heading(node, compact)
  local detail = node.detail:gsub('^\\', ''):gsub('%*$', '')
  if compact and (detail == 'paragraph' or detail == 'subparagraph') then
    return false
  end
  return vim.tbl_contains(headings, detail) or node.kind == kind.Namespace and detail == ''
end

return {
  default_mode = 'compact',
  breadcrumbs_default_mode = 'sections',
  modes = {
    compact = {
      label = 'Compact',
      include = function(node)
        return is_heading(node, true) or node.kind == kind.Object and node.detail == 'frame'
      end,
    },
    sections = {
      label = 'Sections',
      include = function(node)
        return is_heading(node)
      end,
    },
    structure = {
      label = 'Structure',
      include = function(node)
        return is_heading(node)
          or node.kind == kind.Object and environments[node.detail] == true
          or node.kind == kind.Array and lists[node.detail] == true
          or node.kind == kind.EnumMember and node.detail == 'item'
      end,
    },
  },
}
