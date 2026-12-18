local common = require "core.common"
local Locals = require "plugins.ctags.locals"
local Imports = {}

---@class ctags.binding
---@field name? string Original symbol for a named import
---@field module? string
---@field line integer
---@field paths table<string,boolean>

-- Import strings are hints about indexed files, never paths to read or run.
-- Prefer an exact relative match, then a matching module suffix.
local function resolve(index, path, spec)
  local paths, best = {}, 0
  local suffix = spec:gsub("\\", "/"):gsub("::", "/")
  local relative = suffix:match("^%.+/")
  local ext = type(path) == "string" and path:match("%.[^./\\]+$")
  if not suffix:find("/", 1, true) and not suffix:match("%.[ch]p?p?$")
    and not (ext and suffix:sub(-#ext) == ext) then
    suffix = suffix:gsub("^%.+", ""):gsub("%.", "/")
  end
  local dir = type(path) == "string" and common.dirname(path)
  local local_path
  if dir then
    local ok, normalized = pcall(common.normalize_path, dir .. PATHSEP .. suffix:gsub("/", PATHSEP))
    if ok then local_path = normalized:gsub("\\", "/") end
  end
  suffix = suffix:gsub("^%./", "")
  local stem = suffix:match("([^/]+)$")
  if not stem then return paths end
  stem = stem:gsub("%.[^.]+$", "")
  for target in pairs(index.modules[stem] or {}) do
    local full = target:gsub("\\", "/")
    local bare = full:gsub("%.[^./]+$", "")
    local folder, name = bare:match("^(.*)/([^/]+)$")
    if name ~= "init" and name ~= "__init__" and name ~= "index" and name ~= "mod" then folder = nil end
    local rank = 0
    if local_path and (full == local_path or bare == local_path or folder == local_path) then
      rank = 2
    elseif not relative then
      local tail = "/" .. suffix
      if ("/" .. full):sub(-#tail) == tail or ("/" .. bare):sub(-#tail) == tail
        or (folder and ("/" .. folder):sub(-#tail) == tail) then rank = 1 end
    end
    if rank > best then best, paths = rank, {} end
    if rank > 0 and rank == best then paths[target] = true end
  end
  return paths
end

local function parse(text, add)
  local assignment = text:gsub("^%s*[%a_]+%s+([%w_$]+%s*=)", "%1")
  local name, spec = assignment:match("^%s*([%w_$]+)%s*=%s*require%s*%(?%s*['\"]([^'\"]+)['\"]")
  if spec then add(spec, name) return end
  spec = text:match("^%s*#%s*include%s*[<\"]([^>\"]+)")
    or text:match("^%s*require[%w_]*%s*%(?%s*['\"]([^'\"]+)")
    or text:match("^%s*require[%w_]*%s+__DIR__%s*%.%s*['\"]/([^'\"]+)")
    or text:match("^%s*source%s*%(?%s*['\"]([^'\"]+)")
  if spec then add(spec) return end
  local list
  spec, list = text:match("^%s*from%s+([%w_.]+)%s+import%s+([%w_,%s*]+)")
  if not spec then spec, list = text:match("^%s*use%s+([%w_:]+)::%s*{([^}]+)}") end
  if not spec then
    list, spec = text:match("^%s*import%s+(.+)%s+from%s*['\"]([^'\"]+)['\"]")
    if spec then
      name = list:match("^%*%s+as%s+([%w_$]+)")
      if name then add(spec, name) return end
      list = list:gsub("^type%s+", "")
      local default = list:match("^([%w_$]+)")
      if default then add(spec, default, nil, true) end
      list = list:match("{(.-)}")
    end
  end
  if spec then
    for item in (list or ""):gmatch("[^,]+") do
      local original, alias = item:match("^%s*([%w_$]+)%s+as%s+([%w_$]+)")
      original = original or item:match("^%s*([%w_$]+)")
      add(spec, alias or original, original)
    end
    return
  end
  list = text:match("^%s*import%s+([^;#]+)") or text:match("^%s*use%s+([^;]+)")
  if not list then return end
  for item in list:gmatch("[^,]+") do
    spec = item:match("^%s*([%w_.:\\/]+)")
    if spec then
      local leaf = spec:match("([%w_]+)$")
      local alias = item:match("%s+as%s+([%w_]+)")
      local named = spec:find("[\\:]") or (leaf and leaf:match("^%u"))
      add(spec, alias or leaf, named and leaf or nil)
    end
  end
end

function Imports.collect(index, file, doc, line, visible, in_block)
  local imports, preferred = {}, {}
  if not file or not file.buffer then return imports, preferred end
  local resolved = {}
  local function bind(n, spec, alias, name, default)
    if in_block and not in_block(n) then return end
    if alias and visible[alias] and visible[alias].line ~= n then return end
    local paths = resolved[spec] or resolve(index, file.path, spec)
    resolved[spec] = paths
    for path in pairs(paths) do preferred[path] = true end
    if default then
      local path = next(paths)
      if path and not next(paths, path) then
        local source = index.files[path]
        name = source and source.default_export
      end
    end
    if alias then
      imports[alias] = { name = name, paths = paths, line = n,
        module = spec:match("([%w_]+)$") }
    end
  end
  -- Use Ctags reference roles even for languages with no syntax plugin.
  for i, ref in ipairs(file.references) do
    if i > 512 then break end
    if ref.line <= line and (ref.kind == "header" or ref.kind == "module"
      or (ref.roles and ref.roles:lower():find("import", 1, true)))
      and doc.lines[ref.line] and doc.lines[ref.line]:find(ref.name, 1, true)
      and Locals.is_code(doc, ref.line) then
      bind(ref.line, ref.scope or ref.name, ref.scope and ref.name, ref.scope and ref.name)
    end
  end
  for n = 1, math.min(line, 512) do
    local text = doc.lines[n]
    if #text < 2048 and (text:find("import", 1, true) or text:find("require", 1, true)
      or text:find("include", 1, true) or text:match("^%s*use%s") or text:match("^%s*source"))
      and Locals.is_code(doc, n) then
      parse(text, function(...) bind(n, ...) end)
    end
  end
  return imports, preferred
end

return Imports
