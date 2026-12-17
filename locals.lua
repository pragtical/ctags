local syntax = require "core.syntax"
local tokenizer = require "core.tokenizer"
local Locals = {}

Locals.kinds = {
  ["local"] = true, parameter = true, localvar = true, localVariable = true,
  functionVar = true, argument = true, param = true
}

local functions = {
  ["function"] = true, method = true, procedure = true, subroutine = true,
  constructor = true, generator = true, func = true, fun = true, macro = true,
  mixin = true, task = true, feature = true, process = true, submethod = true
}

-- Some parsers enable function locals by default. Keep them out of the
-- project index too, without hiding e.g. a schema's public parameters.
function Locals.is_local(tag)
  if not Locals.kinds[tag.kind] then return false end
  if tag.scope then
    return functions[tag.scopeKind] or tag.kind:lower():match("^local") ~= nil
  end
  -- Some parsers give local variables a range but no explicit scope.
  return tag.kind == "local" and tag["end"] ~= nil
end

-- Some parsers provide only a start line. Use Pragtical's tokenization to
-- skip comments and strings when finding the closing brace or "end".
local function code(cache, doc, line)
  local text = doc.lines[line]
  local previous = cache[line - 1]
  local state = previous and previous.state
  local old = cache[line]
  if old and old.text == text and old.initial == state then return old.code end
  local tokens, next_state = tokenizer.tokenize(cache.syntax, text, state)
  local parts = {}
  for _, kind, token in tokenizer.each_token(tokens) do
    if kind:find("comment", 1, true) or kind:find("string", 1, true) then
      token = (" "):rep(#token)
    end
    parts[#parts + 1] = token
  end
  local result = table.concat(parts)
  if cache.syntax == syntax.plain_text_syntax then result = result:gsub("//.*", "") end
  cache[line] = { text = text, code = result, initial = state, state = next_state }
  return result
end

-- Fill simple gaps in signatures across parsers. Explicit parameter tags
-- take precedence. Avoid guessing the order of arbitrary name/type pairs.
local function parameter_names(owner, add)
  local args = owner.signature
  if not args or #args > 4096 or not args:match("^%b()$") then return end
  for param in args:sub(2, -2):gmatch("[^,]+") do
    local arg = param:match("^%s*(.-)%s*$"):gsub("%s*=.*$", "")
    local name = arg:match("%$([%a_\128-\255][%w_\128-\255]*)$")
      or arg:match("^%.*([%a_\128-\255][%w_\128-\255]*)$")
      or arg:match("^([%a_\128-\255][%w_\128-\255]*)%s*:[^:]")
    if name and name ~= "void" then add(name, owner.line, "parameter") end
  end
end

local function fallback(file, doc, owner, line, col, add)
  local language = owner.language
  if owner.last and language ~= "Lua" and language ~= "JavaScript" then return true end
  local depth, started = 0, false
  -- Bound work on malformed, generated and minified sources.
  if line - owner.line > 1500 then return false end
  -- Start in PHP source mode even if the highlighter has not yet reached
  -- this function from the opening PHP tag in the outer HTML document.
  if not file.lexical or file.lexical.owner ~= owner then
    file.lexical = { owner = owner, syntax = language == "PHP" and syntax.get("file.phps") or doc.syntax }
  end
  for n = owner.line, line do
    if not doc.lines[n] or #doc.lines[n] > 16384 then return false end
    local text = code(file.lexical, doc, n)
    if n == line then text = text:sub(1, col - 1) end
    if language == "Lua" then
      for word in text:gmatch("[%a_][%w_]*") do
        if word == "function" or word == "if" or word == "do" or word == "repeat" then
          depth, started = depth + 1, true
        elseif word == "end" or word == "until" then
          depth = depth - 1
          if depth <= 0 then return false end
        end
      end
      local names = text:match("%f[%w_]local%s+([%w_,%s]+)")
      if names and not names:match("^function%s") then
        for name in names:gmatch("[%a_][%w_]*") do add(name, n, "local") end
      end
    else
      for brace in text:gmatch("[{}]") do
        if brace == "{" then
          depth, started = depth + 1, true
        elseif started then
          depth = depth - 1
          if depth <= 0 then return false end
        end
      end
      -- Common declaration forms in brace-delimited function bodies.
      for name in text:gmatch("%f[%a]let%s+mut%s+([%a_][%w_]*)") do add(name, n, "local") end
      for word, name in text:gmatch("%f[%a_]([%a_]+)%s+([%a_$][%w_$]*)") do
        if (word == "var" or word == "let" or word == "const" or word == "val")
          and name ~= "mut" then add(name, n, "local") end
      end
    end
  end
  -- With neither an end line nor an opening delimiter, only trust names
  -- explicitly scoped by the parser. A closing delimiter returns false.
  if started then return true end
end

function Locals.visible(file, doc, line, col)
  if not file or not file.buffer then return end
  local owner
  for i = #file.tags, 1, -1 do
    local tag = file.tags[i]
    if tag.line <= line and (functions[tag.kind] or (file.local_scopes and file.local_scopes[tag.kind]))
      and (not tag.last or line <= tag.last) then
      owner = tag
      break
    end
  end
  if not owner or not doc.lines[owner.line] then return end
  local found = {}
  local function add(name, n, kind)
    found[name] = {
      name = name, line = n, path = file.path, scope = owner.name, kind = kind,
      language = owner.language, declaration = doc.lines[n]:match("^%s*(.-)%s*$")
    }
  end
  local bounded = fallback(file, doc, owner, line, col, add)
  if bounded == false then return end
  if not bounded then found = {} end
  local parameters
  for _, tag in ipairs(file.locals or {}) do
    if tag.line >= owner.line and tag.line <= line and tag.language == owner.language
      and ((tag.scope and tag.scope:match("([^.:/\\]+)$") == owner.name) or (not tag.scope and owner.last))
    then
      local name = tag.name:gsub("^%$", "")
      if tag.line < line or doc.lines[line]:sub(1, col - 1):find(name, 1, true) then
        found[name] = tag
        if tag.kind == "parameter" or tag.kind == "param" then parameters = true end
      end
    end
  end
  if bounded and not parameters then
    parameter_names(owner, function(name, n, kind)
      if not found[name] then add(name, n, kind) end
    end)
  end
  return found
end

return Locals
