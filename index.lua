local core = require "core"

---@class ctags.tag
---@field name string
---@field path string|core.doc Absolute path, or the document for an untitled buffer
---@field line integer
---@field last? integer
---@field kind string
---@field scope? string
---@field scope_kind? string
---@field language? string
---@field signature? string
---@field declaration? string
---@field typeref? string
---@field access? string
---@field inherits? string
---@field roles? string
---@field library? string
---@field category? string

---@class ctags.file
---@field path string|core.doc
---@field filename string
---@field text? string
---@field tags ctags.tag[]
---@field references ctags.tag[]
---@field languages table<string,boolean>
---@field buffer? boolean
---@field sorted? boolean
---@field locals? ctags.tag[]
---@field local_scopes? table<string, boolean>
---@field language? string Primary Ctags parser, excluding guest parsers
---@field default_export? string Name of an explicit default export

local Index = {}
Index.__index = Index

function Index.new()
  return setmetatable({
    files = {}, names = {}, prefixes = {}, members = {}, derived = {}, bases = {},
    modules = {}, count = 0
  }, Index)
end

local function prefix(name)
  return name:sub(1, 2):lower()
end

-- Ctags can qualify a type or a scope with a namespace. Keep the final
-- component for matching a receiver at a call site.
local function short_type(text)
  if not text then return end
  if text:match("^[%w_\128-\255]+$") then return text end
  -- Match from the end. Trying every starting offset in a long qualified
  -- name makes minified JavaScript and deeply nested JSON expensive.
  local reversed = text:reverse()
  local first = text:find("<", 1, true)
  local last = first and reversed:find(">", 1, true)
  if last and first + last <= #text then
    reversed = reversed:sub(1, last - 1) .. text:sub(1, first - 1):reverse()
  end
  local name = reversed:match("^[%s%*&%[%]?!]*([%w_\128-\255]+)")
  return name and name:reverse()
end
Index.short_type = short_type

-- A comma inside a generic argument list does not separate base classes.
local function bases(text)
  return text:gsub("%b<>", ""):gsub("%b[]", ""):gsub("%b()", ""):gmatch("[^,]+")
end

local function link(map, key, item, add)
  if not key then return end
  local set = map[key] or {}
  set[item] = add or nil
  map[key] = (add or next(set)) and set or nil
end

-- A spelling is a completion candidate as long as it has a definition or
-- a member. Keep scopes out of the definition index used by navigation.
function Index:has_completion(name)
  return self.names[name] ~= nil or self.members[name] ~= nil
end

local function link_name(index, map, name, tag, add)
  if not name then return end
  local previous = map[name]
  link(map, name, tag, add)
  if previous ~= map[name] then
    link(index.prefixes, prefix(name), name, index:has_completion(name))
  end
end

local function index_tag(index, tag, add)
  link_name(index, index.names, tag.name, tag, add)
  if tag.scope then link_name(index, index.members, short_type(tag.scope), tag, add) end
  if tag.inherits then
    link(index.bases, tag.name, tag, add)
    for base in bases(tag.inherits) do
      link(index.derived, short_type(base), tag, add)
    end
  end
end

-- Resolve imports against indexed paths only. Keep a basename bucket so
-- adding or closing one file never requires walking the rest of the project.
local function link_module(index, path, file, add)
  if type(path) ~= "string" or file.library then return end
  local stem = path:gsub("\\", "/"):gsub("%.[^./]+$", "")
  local name = stem:match("[^/]+$")
  link(index.modules, name, path, add)
  if name == "init" or name == "__init__" or name == "index" or name == "mod" then
    link(index.modules, stem:match("([^/]+)/[^/]+$"), path, add)
  end
end

-- A set per spelling keeps overloads and homonyms separate.
function Index:replace(path, file, checkpoint)
  local old = self.files[path]
  if old then
    link_module(self, path, old, false)
    for _, tag in ipairs(old.tags) do index_tag(self, tag, false) end
    self.count = self.count - #old.tags
  end
  self.files[path] = nil
  if not file then return end
  link_module(self, path, file, true)

  -- Library records are already in input order.
  if not file.library and not file.sorted then
    table.sort(file.tags, function(a, b)
      if a.line ~= b.line then return a.line < b.line end
      return a.name < b.name
    end)
    file.sorted = true
  end
  file.default_export = nil
  for i, tag in ipairs(file.tags) do
    index_tag(self, tag, true)
    if not tag.scope and tag.declaration and tag.declaration:match("^export%s+default%s") then
      file.default_export = tag.name
    end
    if checkpoint and i % 1024 == 0 then checkpoint() end
  end
  self.files[path] = file
  self.count = self.count + #file.tags
end

function Index.location(tag)
  if tag.library then return tag.library end
  local path = tag.path
  if type(path) == "string" then
    path = core.normalize_to_project_dir(path)
  else
    path = path:get_name()
  end
  return path .. ":" .. tag.line
end

function Index.label(tag)
  local separator = (tag.language == "C++" or tag.language == "PHP") and "::" or "."
  return (tag.scope and tag.scope .. separator or "") .. tag.name .. (tag.signature or "")
end

function Index.detail(tag)
  local text = (tag.language or "") .. " " .. tag.kind
  if tag.category then text = text .. " · " .. tag.category end
  if tag.access then text = text .. " · " .. tag.access end
  if tag.roles then text = text .. " · " .. tag.roles end
  if tag.typeref then text = text .. " · " .. tag.typeref:gsub("^unknown:", "") end
  if tag.inherits then text = text .. " · inherits " .. tag.inherits end
  return text .. " · " .. Index.location(tag)
end

local function relevant(file, tag)
  if not file or not next(file.languages) then return true end
  if file.languages[tag.language] then return true end
  -- C headers are frequently parsed as C++ and shared by both languages.
  return (tag.language == "C" and file.languages["C++"])
    or (tag.language == "C++" and file.languages.C)
end

local function score(tag, path, file, qualifier, query)
  local value = 0
  if tag.library and not qualifier and not tag.scope then value = value + 5 end
  if tag.library and tag.library ~= "Built-ins" then value = value + 1 end
  if relevant(file, tag) then value = value + 100 end
  if qualifier and tag.scope and (tag.scope == qualifier
    or tag.scope:match("([^%.:/]+)$") == qualifier) then value = value + 50 end
  if tag.path == path then value = value + 25 end
  if query then
    if query.preferred[tag.path] then value = value + 16 end
    if not qualifier and query.scope and tag.scope == query.scope then value = value + 30 end
    if tag.path == path and tag.line <= query.line then value = value + 3 end
  end
  if not qualifier and tag.scope then value = value - 5 end
  if tag.signature then value = value + 2 end
  if tag.kind == "prototype" or tag.kind == "declaration" then value = value - 10 end
  return value
end

local function before(a, b)
  if a.path ~= b.path then return tostring(a.path) < tostring(b.path) end
  if a.line ~= b.line then return a.line < b.line end
  return a.name < b.name
end

local function canonical(scope)
  return (scope:gsub("[:\\]+", "."):gsub("^%.", ""))
end

local function qualified_name(tag)
  return tag.scope and canonical(tag.scope) .. "." .. tag.name or tag.name
end

-- Narrow a lookup only when we have evidence for the complete name. Some
-- parsers qualify the type of a variable but use short scopes on methods.
function Index:qualified_scope(name, text)
  if not text or not text:find("[.:\\]") then return end
  local scope = text:gsub("^%w+:([^:])", "%1"):gsub("%b<>", "")
    :match("([%w_.:\\]+)[%s%*&?!]*$")
  if not scope then return end
  scope = canonical(scope)
  if scope == name then return end
  for tag in pairs(self.members[name] or {}) do
    if canonical(tag.scope) == scope then return scope end
  end
  if not self.members[name] then
    for tag in pairs(self.bases[name] or {}) do
      if qualified_name(tag) == scope then return scope end
    end
  end
end

local function sorted_tags(entries, path, file, qualifier, query)
  local results, scores = {}, {}
  for tag in pairs(entries or {}) do
    results[#results + 1] = tag
    scores[tag] = score(tag, path, file, qualifier, query)
  end
  table.sort(results, function(a, b)
    if scores[a] ~= scores[b] then return scores[a] > scores[b] end
    return before(a, b)
  end)
  return results
end

function Index:lookup(name, path, qualifier, query)
  return sorted_tags(self.names[name], path, self.files[path], qualifier, query)
end

-- For an explicit receiver prefer its own members. Fall back to the complete
-- ranked list if the receiver is untyped or the parser didn't emit scopes.
function Index:definitions(name, path, qualifier, query)
  local binding = query and not qualifier and query.imports[name]
  if binding and binding.name then name = binding.name end
  if self:has_members(qualifier, query) then
    local members = self:member_names(qualifier, path, query, name)[name]
    return sorted_tags(members, path, self.files[path], qualifier, query)
  end
  local results = self:lookup(name, path, qualifier, query)
  local file = self.files[path]
  if file and results[1] and relevant(file, results[1]) then
    while #results > 0 and not relevant(file, results[#results]) do results[#results] = nil end
  end
  if query and not qualifier then
    local scoped, imported = {}, {}
    for _, tag in ipairs(results) do
      if query.qualified and qualified_name(tag) == query.qualified
        or not query.qualified and query.scope and tag.scope == query.scope then
        scoped[#scoped + 1] = tag
      end
      if (binding and binding.paths or query.preferred)[tag.path] then imported[#imported + 1] = tag end
    end
    if #scoped > 0 then return scoped end
    if #imported > 0 and (binding or results[1].path ~= path) then return imported end
  end
  return results
end

function Index:type_of(name, path, library, local_tag, query)
  if local_tag then
    local typename = short_type(local_tag.typeref)
    if typename and (self:has_completion(typename) or (library and library:has_completion(typename))) then
      return typename
    end
    return
  end
  for _, tag in ipairs(self:definitions(name, path, nil, query)) do
    local typename = short_type(tag.typeref)
    if typename and (self:has_completion(typename) or (library and library.members[typename])) then
      return typename
    end
  end
end

function Index:references(name)
  local results = {}
  for _, file in pairs(self.files) do
    for _, tag in ipairs(file.references) do
      if tag.name == name then results[#results + 1] = tag end
    end
  end
  table.sort(results, before)
  return results
end

function Index:has_members(scope, query)
  return scope and (self.members[scope] or self.bases[scope] or (query and query.module))
end

-- Breadth first so overrides hide more distant definitions without losing
-- overloads at the same depth. Limit work on cycles and generated hierarchies.
function Index:member_names(qualifier, path, query, only)
  local names, depths, file = {}, {}, self.files[path]
  local function offer(tag, depth)
    if (only and tag.name ~= only) or not relevant(file, tag) then return end
    if depth > 0 and tag.access == "private" then return end
    if not depths[tag.name] then names[tag.name], depths[tag.name] = {}, depth end
    if depth == depths[tag.name] then names[tag.name][tag] = depth end
  end
  if query and query.module then
    for target in pairs(query.module) do
      local source = self.files[target]
      for _, tag in ipairs(source and source.tags or {}) do
        if not tag.scope then
          if tag.access ~= "private" and not (tag.declaration and tag.declaration:match("^local%s")) then
            offer(tag, 0)
          end
        elseif tag.scope_kind == "module" or tag.scope_kind == "namespace"
          or tag.scope_kind == "unknown" then offer(tag, 0) end
      end
    end
    return names
  end
  local queue, seen = {}, {}
  local function enqueue(name, qualified, depth)
    local key = qualified or name
    if not key or seen[key] or #queue >= 128 then return end
    seen[key] = true
    queue[#queue + 1] = { name = name, qualified = qualified, depth = depth }
  end
  enqueue(qualifier, query and query.qualified, 0)
  local i = 1
  while i <= #queue do
    local scope, depth, qualified = queue[i].name, queue[i].depth, queue[i].qualified
    local preferred = depth == 0 and query and query.target
    local function collect(source)
      local members = source.members[scope]
      if not members or (only and not source.names[only]) then return end
      for tag in pairs(only and source.names[only] or members) do
        if members[tag] and (not preferred or preferred[tag.path])
          and (not qualified or canonical(tag.scope) == qualified) then
          offer(tag, depth)
        end
      end
    end
    collect(self)
    if depth > 0 and query and query.library then collect(query.library) end
    for tag in pairs(self.bases[scope] or {}) do
      if relevant(file, tag) and (not preferred or preferred[tag.path])
        and (not qualified or qualified_name(tag) == qualified) then
        for base in bases(tag.inherits) do
          local name = short_type(base)
          if name then
            local full = tag.scope and not base:find("[.:\\]") and tag.scope .. "." .. name or base
            enqueue(name, self:qualified_scope(name, full), depth + 1)
          end
        end
      end
    end
    i = i + 1
  end
  return names
end

function Index:implementations(name, path)
  local results, queue, seen, emitted = {}, { name }, { [name] = true }, {}
  local i = 1
  while i <= #queue do
    for tag in pairs(self.derived[queue[i]] or {}) do
      if relevant(self.files[path], tag) and not emitted[tag] and tag.name ~= name then
        emitted[tag] = true
        results[#results + 1] = tag
        if not seen[tag.name] then
          queue[#queue + 1] = tag.name
          seen[tag.name] = true
        end
      end
    end
    i = i + 1
  end
  table.sort(results, before)
  return results
end

-- Scope fields can also contain headings, file paths or internal names
-- generated by Ctags for anonymous structures.
local function named_scope(scope)
  return not scope:find("[%s/]") and not scope:match("__anon%x+$")
end

local function best_match(entries, path, file, qualifier, infer_scope, query, binding)
  if not entries then return end
  local best, rank
  for tag, depth in pairs(entries) do
    if relevant(file, tag) and (not infer_scope or named_scope(tag.scope))
      and (not binding or not next(binding.paths) or binding.paths[tag.path]) then
      local value = score(tag, path, file, qualifier, query)
      if type(depth) == "number" then value = value - depth * 60 end
      if binding then value = value + 40 end
      if not best or value > rank or (value == rank and before(tag, best)) then
        best, rank = tag, value
      end
    end
  end
  return best, rank
end

function Index.scope_kind(tag)
  return tag.scope_kind ~= "unknown" and tag.scope_kind or "scope"
end

-- Limit sorting and allocation for common prefixes with thousands of hits.
-- The exact spelling must survive even when the popup is limited to one row.
local function ahead(name, rank, other)
  if rank ~= other.rank then return rank > other.rank end
  if #name ~= #other.name then return #name < #other.name end
  return name < other.name
end

local function keep_completion(matches, name, tag, rank, inferred)
  if matches[100] and not ahead(name, rank, matches[100]) then return end
  local lo, hi = 1, #matches + 1
  while lo < hi do
    local mid = math.floor((lo + hi) / 2)
    if ahead(name, rank, matches[mid]) then hi = mid else lo = mid + 1 end
  end
  table.insert(matches, lo, { name = name, tag = tag, rank = rank, inferred = inferred })
  matches[101] = nil
end

function Index:complete(partial, path, qualifier, query)
  local file = self.files[path]
  local needle = partial:lower()
  local scoped = self:has_members(qualifier, query)
  local names
  if scoped then
    names = self:member_names(qualifier, path, query)
  elseif #needle >= 2 then
    names = self.prefixes[prefix(needle)] or {}
  else
    -- Start short queries with local definitions, then sample other files.
    names = {}
    local count = 0
    local function consider(name)
      if name and not names[name] and name:sub(1, #needle):lower() == needle then
        names[name] = true
        count = count + 1
      end
    end
    local function add_candidates(source)
      for _, tag in ipairs(source.tags) do
        if relevant(file, tag) then
          consider(tag.name)
          if not qualifier and tag.scope then consider(short_type(tag.scope)) end
          if count >= 250 then return end
        end
      end
    end
    if file then add_candidates(file) end
    for target in pairs(query and query.preferred or {}) do
      if self.files[target] then add_candidates(self.files[target]) end
    end
    for _, source in pairs(self.files) do
      if count >= 250 then break end
      if source ~= file then add_candidates(source) end
    end
    -- The exact name can live outside the short-prefix sample.
    if self:has_completion(partial) then names[partial] = true end
  end
  local matches = {}
  local function consider(name)
    if name:sub(1, #needle):lower() == needle
      and not name:find("%s") and not name:match("^%d+$")
    then
      local binding = not qualifier and query and query.imports[name]
      local target = binding and binding.name or name
      local entries = scoped and names[name] or self.names[target]
      local best, rank = best_match(entries, path, file, qualifier, false, query, binding)
      if not best and binding and not binding.name and next(binding.paths) then
        best = { name = name, kind = "module", line = binding.line, path = path,
          language = file.language, category = "Imported module" }
        rank = 140
      end
      if not best and binding then best, rank = best_match(self.names[name], path, file, qualifier, false, query) end
      -- Some parsers emit only the members of a module or type. Use a
      -- matching member as evidence only when no relevant definition exists.
      local inferred = not best and not qualifier
      if inferred then
        best, rank = best_match(self.members[target], path, file, nil, true, query, binding)
      end
      if best then
        -- Prefer a nearly complete name over a longer sibling. Keep the
        -- adjustment smaller than the boost for an explicitly imported file.
        if #partial > 0 then rank = rank - math.min(10, #name - #partial) end
        if name:sub(1, #partial) == partial then rank = rank + 6 end
        keep_completion(matches, name, best, name == partial and math.huge or rank, inferred)
      end
    end
  end
  for name in pairs(names) do consider(name) end
  if query and not qualifier then
    for name in pairs(query.imports) do
      if not names[name] then consider(name) end
    end
  end
  local items = {}
  for _, match in ipairs(matches) do
    local tag = match.tag
    if match.inferred then
      tag = {
        name = match.name, kind = Index.scope_kind(tag),
        language = tag.language, path = tag.path, line = tag.line, library = tag.library,
        category = "Inferred from member " .. tag.name
      }
    end
    local detail = Index.detail(tag)
    if tag.declaration and tag.scope then detail = tag.scope .. " · " .. detail end
    items[match.name] = {
      tag = tag, inferred = match.inferred, rank = match.rank,
      desc = "`" .. (tag.declaration or Index.label(tag)) .. "`\n\n" .. detail
    }
  end
  return items
end

local function better(a, b)
  if a.score ~= b.score then return a.score > b.score end
  if a.tag.name ~= b.tag.name then return a.tag.name < b.tag.name end
  return before(a.tag, b.tag)
end

-- Keep a small ranked window for workspace queries. Broad matches can return
-- tens of thousands of tags, and sorting all of them stalls the command bar.
local function offer(matches, tag, value)
  if #matches == 200 and value < matches[200].score then return end
  local item = { tag = tag, score = value }
  local lo, hi = 1, #matches + 1
  while lo < hi do
    local mid = math.floor((lo + hi) / 2)
    if better(item, matches[mid]) then hi = mid else lo = mid + 1 end
  end
  if lo <= 200 then
    table.insert(matches, lo, item)
    matches[201] = nil
  end
end

function Index:search(query, tags, checkpoint)
  local matches = {}
  if tags then
    for _, tag in ipairs(tags) do
      local value = query == "" and 0 or system.fuzzy_match(Index.label(tag), query)
        or system.fuzzy_match(Index.detail(tag), query)
      if value then matches[#matches + 1] = { tag = tag, score = value } end
    end
    if query ~= "" then table.sort(matches, better) end
  else
    -- Keep iteration valid if a buffer closes while the query is suspended.
    local files = self.files
    if checkpoint then
      files = {}
      for _, file in pairs(self.files) do files[#files + 1] = file end
    end
    for _, file in pairs(files) do
      for i, tag in ipairs(file.tags) do
        local rank = query == "" and 0 or system.fuzzy_match(tag.name, query)
        if not rank and tag.scope then
          rank = system.fuzzy_match(tag.scope .. "." .. tag.name, query)
        end
        if rank then offer(matches, tag, rank) end
        if query == "" and #matches == 200 then break end
        if checkpoint and i % 1024 == 0 and not checkpoint() then return {} end
      end
      if query == "" and #matches == 200 then break end
      if checkpoint and not checkpoint() then return {} end
    end
  end
  local results = {}
  for i, item in ipairs(matches) do
    results[i] = { text = Index.label(item.tag), info = Index.detail(item.tag), tag = item.tag }
  end
  return results
end

return Index
