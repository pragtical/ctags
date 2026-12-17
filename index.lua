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

local Index = {}
Index.__index = Index

function Index.new()
  return setmetatable({
    files = {}, names = {}, prefixes = {}, members = {}, derived = {}, count = 0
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
  local name = reversed:match("^[%s%*&%[%]]*([%w_\128-\255]+)")
  return name and name:reverse()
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
    for base in tag.inherits:gmatch("[^,]+") do
      link(index.derived, short_type(base), tag, add)
    end
  end
end

-- A set per spelling keeps overloads and homonyms separate.
function Index:replace(path, file, checkpoint)
  local old = self.files[path]
  if old then
    for _, tag in ipairs(old.tags) do index_tag(self, tag, false) end
    self.count = self.count - #old.tags
  end
  self.files[path] = nil
  if not file then return end

  -- Library records are already in input order.
  if not file.library and not file.sorted then
    table.sort(file.tags, function(a, b)
      if a.line ~= b.line then return a.line < b.line end
      return a.name < b.name
    end)
    file.sorted = true
  end
  for i, tag in ipairs(file.tags) do
    index_tag(self, tag, true)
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

local function score(tag, path, file, qualifier)
  local value = 0
  if tag.library and not qualifier and not tag.scope then value = value + 5 end
  if tag.library and tag.library ~= "Built-ins" then value = value + 1 end
  if relevant(file, tag) then value = value + 100 end
  if qualifier and tag.scope and (tag.scope == qualifier
    or tag.scope:match("([^%.:/]+)$") == qualifier) then value = value + 50 end
  if tag.path == path then value = value + 20 end
  if tag.signature then value = value + 2 end
  if tag.kind == "prototype" or tag.kind == "declaration" then value = value - 10 end
  return value
end

local function before(a, b)
  if a.path ~= b.path then return tostring(a.path) < tostring(b.path) end
  if a.line ~= b.line then return a.line < b.line end
  return a.name < b.name
end

function Index:lookup(name, path, qualifier)
  local results, scores = {}, {}
  local file = self.files[path]
  for tag in pairs(self.names[name] or {}) do
    results[#results + 1] = tag
    scores[tag] = score(tag, path, file, qualifier)
  end
  table.sort(results, function(a, b)
    if scores[a] ~= scores[b] then return scores[a] > scores[b] end
    return before(a, b)
  end)
  return results
end

-- For an explicit receiver prefer its own members. Fall back to the complete
-- ranked list if the receiver is untyped or the parser didn't emit scopes.
function Index:definitions(name, path, qualifier)
  local results = self:lookup(name, path, qualifier)
  local members = self.members[qualifier]
  if members then
    local scoped = {}
    for _, tag in ipairs(results) do
      if members[tag] then scoped[#scoped + 1] = tag end
    end
    if #scoped > 0 then return scoped end
  end
  return results
end

function Index:type_of(name, path, library, local_tag)
  if local_tag then
    local typename = short_type(local_tag.typeref)
    if typename and (self.members[typename] or (library and library.members[typename])) then
      return typename
    end
    return
  end
  for _, tag in ipairs(self:lookup(name, path)) do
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

-- Follow inheritance only where it was explicitly reported by the parser.
-- A visited set also handles cyclic and diamond-shaped type hierarchies.
function Index:member_names(qualifier)
  local names, visited = {}, {}
  local function collect(scope)
    if not scope or visited[scope] then return end
    visited[scope] = true
    for tag in pairs(self.members[scope] or {}) do
      link(names, tag.name, tag, true)
    end
    for tag in pairs(self.names[scope] or {}) do
      if tag.inherits then
        for base in tag.inherits:gmatch("[^,]+") do collect(short_type(base)) end
      end
    end
  end
  collect(qualifier)
  return names
end

-- Scope fields can also contain headings, file paths or internal names
-- generated by Ctags for anonymous structures.
local function named_scope(scope)
  return not scope:find("[%s/]") and not scope:match("__anon%x+$")
end

local function best_match(entries, path, file, qualifier, infer_scope)
  if not entries then return end
  local best, rank
  for tag in pairs(entries) do
    if relevant(file, tag) and (not infer_scope or named_scope(tag.scope)) then
      local value = score(tag, path, file, qualifier)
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

function Index:complete(partial, path, qualifier)
  local file = self.files[path]
  local needle = partial:lower()
  local scoped = qualifier and self.members[qualifier]
  local names
  if scoped then
    names = self:member_names(qualifier)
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
    for _, source in pairs(self.files) do
      if count >= 250 then break end
      if source ~= file then add_candidates(source) end
    end
    -- The exact name can live outside the short-prefix sample.
    if self:has_completion(partial) then names[partial] = true end
  end
  local matches = {}
  for name in pairs(names) do
    if name:sub(1, #needle):lower() == needle
      and not name:find("%s") and not name:match("^%d+$")
    then
      local entries = scoped and names[name] or self.names[name]
      local best, rank = best_match(entries, path, file, qualifier)
      -- Some parsers emit only the members of a module or type. Use a
      -- matching member as evidence only when no relevant definition exists.
      local inferred = not best and not qualifier
      if inferred then
        best, rank = best_match(self.members[name], path, file, nil, true)
      end
      if best then
        if name:sub(1, #partial) == partial then rank = rank + 5 end
        matches[#matches + 1] = { name = name, tag = best, rank = rank, inferred = inferred }
      end
    end
  end
  table.sort(matches, function(a, b)
    if (a.name == partial) ~= (b.name == partial) then return a.name == partial end
    if a.rank ~= b.rank then return a.rank > b.rank end
    return a.name < b.name
  end)
  local items = {}
  for i = 1, math.min(100, #matches) do
    local match = matches[i]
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
    items[tag.name] = {
      tag = tag, inferred = match.inferred,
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
