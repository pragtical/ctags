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
local function code_line(cache, doc, line)
  local text = doc.lines[line]
  local previous = cache[line - 1]
  local state = previous and previous.state
  local old = cache[line]
  if old and old.text == text and old.initial == state then return old end
  local row = doc.highlighter and doc.highlighter.lines[line]
  local tokens, next_state
  if row and cache.syntax == doc.syntax and row.text == text
    and row.init_state == state and not row.resume then
    tokens, next_state = row.tokens, row.state
  else
    local resume
    tokens, next_state, resume = tokenizer.tokenize(cache.syntax, text, state)
    if resume then return end
  end
  local parts = {}
  for _, kind, token in tokenizer.each_token(tokens) do
    if kind:find("comment", 1, true) or kind:find("string", 1, true)
      or kind:find("annotation", 1, true) then
      token = (" "):rep(#token)
    end
    parts[#parts + 1] = token
  end
  local result = table.concat(parts)
  if cache.syntax == syntax.plain_text_syntax then result = result:gsub("//.*", "") end
  cache[line] = { text = text, code = result, initial = state, state = next_state }
  return cache[line]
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

-- Keep the open blocks and their declarations as a persistent stack. Each
-- line can reuse the previous result until its text or incoming scope changes.
local caches = setmetatable({}, { __mode = "k" })
local root = {}
local openings = { ["function"] = true, ["if"] = true, ["do"] = true, ["repeat"] = true }
local declarations = { let = true, var = true, val = true, const = true }

local function scan(scope, text, line, lua)
  local opened
  -- Separate adjacent braces (including "{let" and "}}") into tokens.
  if not lua then text = text:gsub("([{}])", " %1 ") end
  local pattern = lua and "([%a_][%w_]*)()" or "([%w_${}]+)()"
  for word, pos in text:gmatch(pattern) do
    if (lua and openings[word]) or word == "{" then
      scope = { outer = scope }
      if not opened and (word == "function" or word == "{") then opened = scope end
    elseif word == "}" or (lua and (word == "end" or word == "until")) then
      scope = scope.outer or root
    elseif lua and (word == "else" or word == "elseif") then
      scope = { outer = scope.outer or root }
    elseif (lua and word == "local") or (not lua and declarations[word]) then
      if word == "let" then pos = text:match("^%s+mut%s+()", pos) or pos end
      repeat
        local name, stop = text:match("^%s*([%a_$][%w_$]*)()", pos)
        if not name or name == "function" then break end
        -- A closing delimiter drops all declarations in this block at once.
        scope = { outer = scope.outer, previous = scope, line = line, name = name }
        pos = lua and text:match("^%s*,()", stop)
      until not pos
    end
  end
  return scope, opened
end

local function lexical_locals(doc, line, col, language, owner)
  local def = doc.syntax
  -- A PHP function may start in an HTML document, without the opening tag.
  if language == "PHP" then def = syntax.get("file.phps") end
  if language == "Lua" and def.name ~= "Lua" then def = syntax.get("file.lua") end
  local symbols = def.symbols
  local lua = language == "Lua" or (symbols["local"] and symbols["end"] and symbols["function"])
  -- Limit file-wide inference to syntaxes with declaration keywords.
  -- Farther into large buffers keep the bounded per-function fallback.
  local from_top = line <= 4096 and (lua or symbols.let or symbols.val or symbols.var)
  local bounded = owner and owner.last and not lua and language ~= "JavaScript"
  if not from_top and (not owner or bounded) then return nil, bounded end
  local first = from_top and 1 or owner.line
  if not from_top and line - first > 1500 then return nil, false end

  local cache = caches[doc]
  if not cache or cache.syntax ~= def or cache.first ~= first or cache.lua ~= lua then
    cache = { syntax = def, first = first, lua = lua }
    caches[doc] = cache
  end
  local scope, body, bytes = root, nil, 0
  for n = first, line do
    bytes = bytes + #doc.lines[n]
    if #doc.lines[n] > 16384 or bytes > 512 * 1024 then return nil, bounded or false end
    local row = code_line(cache, doc, n)
    if not row then return nil, bounded or false end
    local opened
    if n == line then
      scope, opened = scan(scope, row.code:sub(1, col - 1), n, lua)
    else
      if row.incoming ~= scope then
        row.incoming = scope
        row.outgoing, row.opened = scan(scope, row.code, n, lua)
      end
      scope, opened = row.outgoing, row.opened
    end
    if owner and not body and n >= owner.line then body = opened end
  end
  -- Walk from inner to outer so a shadowed name resolves to its closest
  -- declaration. Only an active function can supply signature parameters.
  local names = {}
  while scope do
    if scope == body then bounded = true end
    if scope.name and not names[scope.name] then names[scope.name] = scope.line end
    scope = scope.previous or scope.outer
  end
  if not bounded and body then bounded = false end
  if from_top or bounded then return names, bounded end
  return nil, bounded
end

function Locals.visible(file, doc, line, col)
  if not file or not file.buffer or not doc.lines[line] then return end
  local owner
  for i = #file.tags, 1, -1 do
    local tag = file.tags[i]
    if tag.line <= line and (functions[tag.kind] or (file.local_scopes and file.local_scopes[tag.kind]))
      and (not tag.last or line <= tag.last) then
      owner = tag
      break
    end
  end
  local language = owner and owner.language or file.language
  local names, bounded = lexical_locals(doc, line, col, language, owner)
  if bounded == false then owner = nil end
  if not names and not owner then return end
  local found = {}
  local function add(name, n, kind)
    found[name] = {
      name = name, line = n, path = file.path, kind = kind, language = language,
      scope = bounded and n >= owner.line and owner.name or nil,
      declaration = doc.lines[n]:match("^%s*(.-)%s*$")
    }
  end

  if names and next(names) then
    -- Explicit declarations already have their own kind and location.
    for _, tag in ipairs(file.tags) do
      if tag.line > line then break end
      if names[tag.name] == tag.line then names[tag.name] = nil end
    end
    for name, n in pairs(names) do add(name, n, "local") end
  end
  if not owner then return found end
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
      if not found[name] or found[name].line < n then add(name, n, kind) end
    end)
  end
  return found
end

return Locals
