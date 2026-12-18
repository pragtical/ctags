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
  -- Some parsers keep the general variable/constant kind inside functions.
  if functions[tag.scopeKind] and (tag.kind == "constant" or tag.kind == "variable") then
    return true
  end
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

-- Preserve byte offsets for signature help. A comma inside a type argument,
-- a callback signature or a quoted default does not begin a new parameter.
function Locals.parameters(args, visit)
  if not args or #args > 4096 or args:sub(1, 1) ~= "(" or args:sub(-1) ~= ")" then return end
  local start, depth, quote, escaped = 2, 0
  for i = start, #args do
    local ch = args:sub(i, i)
    if escaped then
      escaped = false
    elseif quote then
      if ch == "\\" then escaped = true elseif ch == quote then quote = nil end
    elseif ch == "'" or ch == '"' or ch == "`" then
      quote = ch
    elseif ch:find("[({%[<]") then
      depth = depth + 1
    elseif depth > 0 and ch:find("[)}%]>]") then
      depth = depth - 1
    elseif depth == 0 and (ch == "," or i == #args) then
      local param = args:sub(start, i - 1)
      local offset, text = param:match("^%s*()(%S.-)%s*$")
      if text and text ~= "void" and visit(text, start + offset - 1) then return end
      start = i + 1
    end
  end
end

-- Fill simple gaps in signatures across parsers. Explicit parameter tags
-- take precedence. Avoid guessing the order of arbitrary name/type pairs.
local function parameter_names(owner, add)
  Locals.parameters(owner.signature, function(param)
    local arg = param:gsub("%s*=.*$", "")
    local name = arg:match("%$([%a_\128-\255][%w_\128-\255]*)$")
      or arg:match("^%.*([%a_\128-\255][%w_\128-\255]*)$")
      or arg:match("^([%a_\128-\255][%w_\128-\255]*)%s*:[^:]")
    if name and name ~= "void" then add(name, owner.line, "parameter") end
  end)
end

-- Keep the open blocks and their declarations as a persistent stack. Each
-- line can reuse the previous result until its text or incoming scope changes.
local caches = setmetatable({}, { __mode = "k" })

-- Import parsing needs the literal module path, but the keyword that
-- introduces it must occur in code, outside comments and string literals.
function Locals.is_code(doc, line)
  local cache = caches[doc]
  local row = cache and cache[line]
  if row and row.text == doc.lines[line] then return row.code:find("%S") end
  local highlight = doc.highlighter and doc.highlighter.lines[line]
  if highlight and highlight.text == doc.lines[line] then
    for _, kind, text in tokenizer.each_token(highlight.tokens) do
      if text:find("%S") then
        return not kind:find("comment", 1, true) and not kind:find("string", 1, true)
      end
    end
  end
  return true
end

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
      scope = { outer = scope, opening = line }
      if not opened and (word == "function" or word == "{") then opened = scope end
    elseif word == "}" or (lua and (word == "end" or word == "until")) then
      scope = scope.outer or root
    elseif lua and (word == "else" or word == "elseif") then
      scope = { outer = scope.outer or root, opening = line }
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
  local braces = owner and (doc.lines[owner.line]:find("{", 1, true)
    or (doc.lines[owner.line + 1] or ""):match("^%s*{"))
  if not from_top and (not owner or (bounded and not braces)) then return nil, bounded end
  local first = from_top and 1 or owner.line
  if not from_top and line - first > 1500 then return nil, bounded or false end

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
  local names, active = {}, {}
  while scope do
    if scope == body then bounded = true end
    if scope.opening then active[scope.opening] = true end
    if scope.name and not names[scope.name] then names[scope.name] = scope.line end
    scope = scope.previous or scope.outer
  end
  if not bounded and body then bounded = false end
  if from_top or bounded then return names, bounded, active, cache end
  return nil, bounded
end

local function callable(file, tag)
  return functions[tag.kind] or (tag.kind == "member" and tag.signature)
    or (file.local_scopes and file.local_scopes[tag.kind])
end

function Locals.visible(file, doc, line, col)
  if not file or not file.buffer or not doc.lines[line] then return end
  local owner
  for i = #file.tags, 1, -1 do
    local tag = file.tags[i]
    if tag.line <= line and callable(file, tag)
      and (not tag.last or line <= tag.last) then
      owner = tag
      break
    end
  end
  local language = owner and owner.language or file.language
  local names, bounded, active, cache = lexical_locals(doc, line, col, language, owner)
  if bounded == false then owner = nil end
  -- A later, already closed function must not hide an enclosing function.
  -- Prefer parser ranges, using the open block stack for missing end lines.
  local parents = {}
  if owner or active then
    for i = #file.tags, 1, -1 do
      local tag = file.tags[i]
      if tag.language == language and tag.line <= line and callable(file, tag)
        and ((tag.last and line <= tag.last) or (active and active[tag.line])) then
        if not owner then owner, bounded = tag, true end
        if tag.line < owner.line then parents[#parents + 1] = tag end
      end
    end
  end
  if not names and not owner then return end
  local found = {}
  local function add(name, n, kind, parent)
    found[name] = {
      name = name, line = n, path = file.path, kind = kind, language = language,
      scope = parent and parent.name or (bounded and n >= owner.line and owner.name or nil),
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
  -- Ctags often gives the end of the declaration as a local's end line.
  -- Check the enclosing block instead, including for local module imports.
  local function in_block(n)
    if not cache or n >= line or n < cache.first or language == "PHP" then return true end
    local row = cache[n]
    local scope = row and row.incoming
    while scope and scope.previous do scope = scope.previous end
    return not scope or not scope.opening or active[scope.opening]
  end
  if not owner then return found, nil, in_block end
  local owners, parameters = { [owner.name] = owner }, {}
  for _, parent in ipairs(parents) do owners[parent.name] = owners[parent.name] or parent end
  for _, tag in ipairs(file.locals or {}) do
    local parent = tag.scope and owners[tag.scope:match("([^.:/\\]+)$")]
    if not tag.scope and owner.last then parent = owner end
    local parameter = tag.kind == "parameter" or tag.kind == "param"
    if parent and tag.line >= parent.line and tag.line <= line and tag.language == language
      and (parameter or in_block(tag.line)) then
      local name = tag.name:gsub("^%$", "")
      if (tag.line < line or doc.lines[line]:sub(1, col - 1):find(name, 1, true))
        and (not found[name] or found[name].line <= tag.line) then
        found[name] = tag
        if parameter then parameters[parent] = true end
      end
    end
  end
  if bounded then
    for _, parent in pairs(owners) do
      if not parameters[parent] then
        parameter_names(parent, function(name, n, kind)
          if not found[name] or found[name].line < n then add(name, n, kind, parent) end
        end)
      end
    end
  end
  return found, bounded and owner or nil, in_block
end

return Locals
