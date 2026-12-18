local Locals = require "plugins.ctags.locals"
local Index = require "plugins.ctags.index"
local Imports = require "plugins.ctags.imports"
local Context = {}

---@class ctags.query
---@field path string|core.doc
---@field line integer
---@field visible table<string,ctags.tag>
---@field scope? string Enclosing method's scope
---@field imports table<string,ctags.binding>
---@field preferred table<string,boolean> Paths imported in this buffer
---@field library? table
---@field receiver? string
---@field module? table<string,boolean> Files backing a module receiver
---@field target? table<string,boolean> Files declaring an imported type
---@field qualified? string Fully qualified type name with dot separators

-- This state belongs to one lookup. Do not put inferred bindings or guesses
-- into the shared symbol index.
---@return ctags.query
function Context.at(index, doc, line, col, library)
  if not line or not col then line, col = doc:get_selection() end
  local path = doc.abs_filename or doc
  local file = index.files[path]
  local visible, owner, in_block = Locals.visible(file, doc, line, col)
  visible = visible or {}
  local imports, preferred = Imports.collect(index, file, doc, line, visible, in_block)
  return { path = path, line = line, visible = visible, scope = owner and owner.scope,
    imports = imports, preferred = preferred, library = library }
end

local function type_name(index, query, text)
  local name = Index.short_type(text)
  if not name then return end
  local binding = query.imports[name]
  if binding and binding.name then
    name = binding.name
    if next(binding.paths) then query.target = binding.paths end
  end
  if index:has_members(name) or (query.library and query.library:has_members(name)) then
    query.qualified = index:qualified_scope(name, text)
    return name
  end
  for tag in pairs(index.names[name] or {}) do
    if tag.kind == "class" or tag.kind == "struct" or tag.kind == "interface" or tag.kind == "type" then
      return name
    end
  end
end

local function definitions(index, query, name, receiver)
  local tags = index:definitions(name, query.path, receiver, query)
  local lib = query.library
  if lib and lib.names[name] and not query.module then
    local project_scope, library_scope = index:has_members(receiver), lib:has_members(receiver)
    if (library_scope and not project_scope) or (#tags == 0 and (library_scope or not project_scope)) then
      return lib:definitions(name, nil, receiver)
    end
  end
  return tags
end
Context.definitions = definitions

-- Walk a short expression backwards, skipping balanced argument lists. Only
-- follow identifiers, calls and member operators, never evaluate source text.
local function expression(text)
  local parts = {}
  local rest = text:reverse()
  for _ = 1, 8 do
    local after_call = rest:match("^%s*%b)(()")
    if after_call then rest = rest:sub(after_call) end
    local name, pos = rest:match("^%s*([%w_\128-\255]+)%$?()")
    if not name then break end
    table.insert(parts, 1, { name = name:reverse(), call = after_call ~= nil })
    rest = rest:sub(pos)
    local op = rest:match("^%s*>%-") or rest:match("^%s*[.:]+%??")
    if not op then break end
    rest = rest:sub(#op + 1)
  end
  return parts
end

local resolve
local function inferred(index, query, tag, depth)
  if not tag or depth > 5 then return end
  local name = type_name(index, query, tag.typeref)
  if name then return name end
  local text = tag.declaration
  if not text or #text > 2048 then return end
  local id = tag.name:gsub("(%W)", "%%%1")
  local annotation = text:match("%f[%w_]" .. id .. "%s*:%s*([%w_.\\]+)")
    or text:match("([%w_\\]+)%s+%$" .. id .. "%f[^%w_]")
  -- Some parsers include the return annotation only in the source pattern.
  if not annotation and tag.signature then
    local after = text:match("%f[%w_]" .. id .. "%s*%b()%s*(.*)")
    if after then
      annotation = after:match("^:%s*%??([%w_.\\]+)") or after:match("^%->%s*([%w_.:\\]+)")
    end
  end
  if annotation then return type_name(index, query, annotation) end
  local rhs = text:match("%f[%w_]" .. id .. "%s*:%s*=%s*(.+)")
    or text:match("%f[%w_]" .. id .. "%s*=%s*(.+)")
  if not rhs then return end
  rhs = rhs:gsub("^new%s+", ""):gsub("[;%s]+$", "")
  if rhs:find("^[%w_$.:\\]+%s*%(") then
    local head = rhs:match("^([%w_$.:\\]+)%s*%(")
    local class = head:match("^(.-)[.:]+new$") or head
    name = type_name(index, query, class)
    if name then return name end
  end
  if rhs:match("^[%w_$.:\\]+$") or rhs:match("^[%w_$.:\\]+%s*%b()$") then
    return resolve(index, query, expression(rhs), depth + 1)
  end
end

resolve = function(index, query, parts, depth)
  local receiver
  for i, part in ipairs(parts) do
    local name = part.name
    local binding = i == 1 and query.imports[name]
    if i == 1 and (name == "self" or name == "this" or name == "cls") and query.scope then
      receiver = type_name(index, query, query.scope) or Index.short_type(query.scope)
    elseif binding and not binding.name and next(binding.paths) then
      query.module = binding.paths
      receiver = name
    else
      local local_tag = i == 1 and query.visible[name]
      local tag
      if not local_tag and (receiver or part.call or not index:has_members(name)) then
        tag = definitions(index, query, name, receiver)[1]
      end
      local module = query.module
      query.module, query.target, query.qualified = nil, nil, nil
      local typed = inferred(index, query, local_tag or tag, depth)
      if not typed and (not local_tag or binding) then
        typed = type_name(index, query, binding and (binding.name or binding.module) or name)
      end
      if module and typed and tag and tag.name == typed then query.target = module end
      receiver = typed or name
    end
  end
  return receiver
end

function Context.type_of(index, query, name, receiver)
  local tag = not receiver and query.visible[name] or definitions(index, query, name, receiver)[1]
  query.module, query.target, query.qualified = nil, nil, nil
  return inferred(index, query, tag, 0) or type_name(index, query, name)
end

function Context.receiver(index, doc, line, start, library, query)
  local left = doc.lines[line]:sub(math.max(1, start - 512), start - 1)
  local prefix = left:match("^(.*)%-%>%s*$") or left:match("^(.-)%??[.:]+%s*$")
  if not prefix then return end
  local parts = expression(prefix)
  if #parts == 0 then return end
  query = query or Context.at(index, doc, line, start, library)
  return resolve(index, query, parts, 0)
end

local function bounds(text, col, separators)
  local start, stop = col, col
  while start > 1 and not separators:find(text:sub(start - 1, start - 1), 1, true) do
    start = start - 1
  end
  while stop <= #text and not separators:find(text:sub(stop, stop), 1, true) do
    stop = stop + 1
  end
  return start, stop
end

-- Try a punctuation-bearing name (e.g. Lisp, CSS or Ruby) when the editor
-- doesn't recognize it, but only if Ctags actually indexed that spelling.
function Context.symbol(index, doc, line, col, library, query)
  if not line then
    local last, stop
    line, col, last, stop = doc:get_selection(true)
    if line == last and col ~= stop then
      return doc:get_text(line, col, last, stop), col, stop
    end
  end
  local text = doc.lines[line]
  local first, last = bounds(text, col, " \t\r\n()[]{}<>;,\"'=:")
  local name = text:sub(first, last - 1)
  if not index.names[name] and not (library and library.names[name]) then
    -- An include path or dotted module name can span several editor words.
    local file = index.files[doc.abs_filename or doc]
    if file and name ~= "" then
      for _, ref in ipairs(file.references) do
        if ref.line == line and ref.name == name then return name, first, last, nil, ref end
      end
    end
    first, last = bounds(text, col, doc:get_non_word_chars(true))
    name = text:sub(first, last - 1)
  end
  if name == "" then return end
  if query then return name, first, last, query.receiver end
  query = Context.at(index, doc, line, last, library)
  query.receiver = Context.receiver(index, doc, line, first, library, query)
  return name, first, last, query.receiver, nil, query
end

-- Track the innermost open call, ignoring quoted strings and commas inside
-- nested calls/collections. Bound the lookback even for minified files.
function Context.call(index, doc, library)
  local line, col = doc:get_selection()
  local stack = {}
  for n = math.max(1, line - 12), line do
    local text = doc.lines[n]
    local stop = n == line and col - 1 or #text
    local quote, escaped
    for i = math.max(1, stop - 1023), stop do
      local ch = text:sub(i, i)
      if escaped then
        escaped = false
      elseif quote then
        if ch == "\\" then escaped = true elseif ch == quote then quote = nil end
      elseif ch == "'" or ch == '"' or ch:byte() == 96 then
        quote = ch
      elseif ch == "(" or ch == "[" or ch == "{" then
        stack[#stack + 1] = { opener = ch, line = n, col = i, argument = 1 }
      elseif ch == ")" or ch == "]" or ch == "}" then
        if #stack > 0 then table.remove(stack) end
      elseif ch == "," and #stack > 0 then
        stack[#stack].argument = stack[#stack].argument + 1
      end
    end
  end
  for i = #stack, 1, -1 do
    local call = stack[i]
    if call.opener == "(" then
      local text = doc.lines[call.line]
      local start = call.col
      while start > 1 and text:sub(start - 1, start - 1):match("%s") do start = start - 1 end
      local name, _, _, receiver, _, query = Context.symbol(index, doc, call.line, start, library)
      if name and (index.names[name] or (library and library.names[name]) or (query and query.imports[name])) then
        return name, receiver, call.argument, query
      end
    end
  end
end

function Context.column(text, name)
  local start, first = 1, nil
  while true do
    local pos, stop = text:find(name, start, true)
    if not pos then return first or text:find("%S") or 1 end
    first = first or pos
    if (pos == 1 or not text:sub(pos - 1, pos - 1):find("[%w_\128-\255]"))
      and not text:sub(stop + 1, stop + 1):find("[%w_\128-\255]")
    then return pos end
    start = stop + 1
  end
end

return Context
