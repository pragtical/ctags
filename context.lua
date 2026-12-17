local Locals = require "plugins.ctags.locals"
local Context = {}

-- Resolve obvious qualifiers and simple, explicitly typed variables. A parser
-- may give us a scope for a method without having a tag for the scope itself.
function Context.receiver(index, doc, line, start, library)
  local left = doc.lines[line]:sub(math.max(1, start - 256), start - 1)
  local name = left:match("([%w_\128-\255]+)%s*[.:]+%s*$")
    or left:match("([%w_\128-\255]+)%s*%->%s*$")
  if not name then return end
  local path = doc.abs_filename or doc
  local file = index.files[path]
  if name == "self" or name == "this" then
    if file then
      for i = #file.tags, 1, -1 do
        local tag = file.tags[i]
        if tag.line <= line and (not tag.last or tag.last >= line) and tag.scope then
          return tag.scope:match("([^.:/\\]+)$")
        end
      end
    end
  end
  if index.members[name] or (library and library.members[name]) then return name end
  local visible = Locals.visible(file, doc, line, start)
  return index:type_of(name, path, library, visible and visible[name]) or name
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
function Context.symbol(index, doc, line, col, library)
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
  return name, first, last, Context.receiver(index, doc, line, first, library)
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
      local name, _, _, receiver = Context.symbol(index, doc, call.line, start, library)
      if name and (index.names[name] or (library and library.names[name])) then
        return name, receiver, call.argument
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
