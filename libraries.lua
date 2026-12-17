local core = require "core"
local common = require "core.common"
local syntax = require "core.syntax"
local Index = require "plugins.ctags.index"
local Tagfile = require "plugins.ctags.tagfile"
local Registry = require "plugins.ctags.registry"
local Storage = require "plugins.ctags.storage"
local builtins = require "plugins.ctags.builtins"

local Libraries = {}
Libraries.__index = Libraries

function Libraries.new(workspace, root)
  return setmetatable({
    workspace = workspace, databases = {}, busy = {},
    root = root or USERDIR .. PATHSEP .. "storage" .. PATHSEP .. "ctags"
  }, Libraries)
end

function Libraries:directory(language)
  return self.root .. PATHSEP .. Storage.language_key(language)
end

function Libraries:language(doc)
  local file = self.workspace.index.files[doc.abs_filename or doc]
  return doc.ctags_language or (file and file.language)
end

function Libraries:get(doc)
  return self.databases[self:language(doc)]
end

local function add_source(db, source, read, yield_fn, path)
  path = path or source
  local tags = {}
  read(function(name, kind, scope, signature, typeref, category)
    kind = db.kinds[kind] or kind
    if kind == "header" then
      db.headers[name] = { tag = { kind = kind }, desc = source }
    else
      tags[#tags + 1] = {
        name = name, kind = kind, scope = scope, signature = signature,
        typeref = typeref, category = category,
        language = db.language, library = source, path = path, line = #tags + 1
      }
    end
  end)
  db.index:replace(path, {
    library = true, tags = tags, languages = { [db.language] = true }, references = {}
  }, yield_fn)
end

local function checkpoint()
  coroutine.yield(0)
end

-- Large JSON indexes can take several hundred milliseconds to decode. A
-- short-lived worker only receives data and returns a normalized tags string.
local function convert_worker(channel, language, source, data)
  local ok, tags, count = pcall(function()
    return require("plugins.ctags.tagfile").generate(language, source, data)
  end)
  local out = require("thread").get_channel(channel)
  out:push({ tags = ok and tags or false, result = ok and count or tostring(tags) })
end

local function convert(language, source, data)
  if #data < 256 * 1024 then
    return Tagfile.generate(language, source, data, checkpoint)
  end
  local threads = require "thread"
  local name = "ctags:" .. core.temp_filename()
  local channel, err = threads.get_channel(name)
  if not channel then return nil, err end
  local worker
  worker, err = threads.create("ctags-convert", convert_worker, name, language, source, data)
  if not worker then return nil, err end
  local deadline = system.get_time() + 30
  repeat
    coroutine.yield(0.02)
    local result = channel:first()
    if result then
      channel:pop()
      worker:wait()
      return result.tags, result.result
    end
  until system.get_time() > deadline
  return nil, "Timed out generating library tags"
end

-- Keep this index separate from project symbols. A downloaded database can
-- never produce a bogus source jump, a rename target or a project reference.
function Libraries:load(language, current_syntax)
  if not language or self.databases[language] then return end
  local kinds = self.workspace.kinds
  local db = { language = language, installed = {}, headers = {}, index = Index.new(),
    kinds = kinds and kinds[language] or {} }
  db.syntax = current_syntax
  self.databases[language] = db
  add_source(db, "Built-ins", function(emit)
    builtins(language, emit)
    for _, item in ipairs(syntax.items) do
      if item.name == language or item.name == language .. " Source" or item == db.syntax then
        for name, kind in pairs(item.symbols or {}) do
          if type(kind) == "string" then emit(name, kind) end
        end
      end
    end
  end)
  local directory, paths = self:directory(language), {}
  for _, file in ipairs(system.list_dir(directory) or {}) do
    local id = file:match("^([%w_.+~-]+)%.tags$")
    if id then
      db.installed[id] = true
      paths[#paths + 1] = directory .. PATHSEP .. file
    end
  end
  for _, path in ipairs((self.workspace.options.libraries or {})[language] or {}) do
    paths[#paths + 1] = path
  end
  if #paths == 0 then return end
  db.loading = true
  core.add_thread(function()
    for _, path in ipairs(paths) do
      if self.databases[language] ~= db then return end
      local file, err = io.open(path, "rb")
      if file then
        local data = file:read("*a")
        file:close()
        if data then
          add_source(db, common.basename(path), function(emit)
            Tagfile.read(data, emit, checkpoint)
          end, checkpoint, path)
        end
      else
        core.warn("Ctags library: %s", err)
      end
    end
    db.loading = false
    core.redraw = true
  end)
end

local function save(directory, id, data)
  if not id:match("^[%w][%w_.+~-]*$") then return nil, "Invalid library name" end
  if not system.get_file_info(directory) then
    local ok, err = common.mkdirp(directory)
    if not ok then return nil, err end
  end
  local temp = core.temp_filename(".part", directory)
  local file, err = io.open(temp, "wb")
  if not file then return nil, err end
  local written, write_err = file:write(data)
  local closed, close_err = file:close()
  if written and closed then
    local ok
    ok, err = Storage.replace(temp, directory .. PATHSEP .. id .. ".tags")
    if ok then return true end
  end
  os.remove(temp)
  return nil, write_err or close_err or err
end

-- Refresh sources sequentially and replace each file only after validation.
-- The "standard" slot follows the latest recommended DevDocs version. A
-- manually selected version has its own stable slug.
function Libraries:install(language, sources)
  local count, errors = 0, {}
  local function advance(i)
    local source = sources[i]
    if not source then
      self.busy[language] = nil
      if count > 0 then
        local previous = self.databases[language]
        self.databases[language] = nil
        self:load(language, previous and previous.syntax)
        core.log("Ctags · %d library tags saved for %s", count, language)
      end
      if #errors > 0 then core.error("Ctags: %s", table.concat(errors, ", ")) end
      core.redraw = true
      return
    end
    self.busy[language] = source.name
    core.redraw = true
    Registry.fetch(source.url, function(data, err)
      core.add_thread(function()
        if data then
          local output, n = convert(language, source, data)
          if output then
            local ok
            ok, err = save(self:directory(language), source.slot or source.id, output)
            if ok then count = count + n end
          else
            err = n
          end
        end
        if err then errors[#errors + 1] = source.id .. " · " .. err end
        advance(i + 1)
      end)
    end)
  end
  advance(1)
end

local function picker(label, choices, submit)
  local names, items = {}, {}
  for _, source in ipairs(choices) do
    names[#names + 1] = source.name
    items[source.name] = source
  end
  core.command_view:enter(label, {
    typeahead = false,
    suggest = function(text) return text == "" and names or common.fuzzy_match(names, text) end,
    validate = function(_, item) return item and items[item.text] ~= nil end,
    submit = function(_, item) submit(items[item.text]) end
  })
end

local function geany_sources(language, done)
  Registry.fetch("https://wiki.geany.org/tags/start", function(html, err)
    local choices = html and Registry.geany(language, html) or {}
    if #choices == 0 then core.error("Ctags: %s", err or "No Geany tags found") end
    done(choices)
  end)
end

function Libraries:choose(view, language, sources)
  local function choose(source) self:install(language, { source }) end
  local position = sources[1] and sources[1].recommended and 2 or 1
  table.insert(sources, position, { name = "Browse Geany tag files..." })
  picker("Library for " .. language, sources, function(source)
    if source.url then return choose(source) end
    self.busy[language] = "Geany"
    geany_sources(language, function(choices)
      self.busy[language] = nil
      if core.active_view == view and #choices > 0 then
        picker("Geany tags for " .. language, choices, choose)
      end
    end)
  end)
end

function Libraries:request(view, mode)
  local language = self:language(view.doc)
  if not language then return core.log("Choose a Ctags language for this document first") end
  if self.busy[language] then return end
  self:load(language, not view.doc.ctags_language and view.doc.syntax)
  local installed = self.databases[language].installed
  local update = mode == "update" and next(installed)
  self.busy[language] = "catalog"
  Registry.catalog(function(docs, err)
    if err then core.warn("Ctags: %s", err) end
    local sources = Registry.choices(language, docs, self.workspace.options.registry)
    local function select_sources(wiki)
      self.busy[language] = nil
      for _, item in ipairs(wiki or {}) do sources[#sources + 1] = item end
      if mode ~= "choose" then
        local selected = {}
        for _, source in ipairs(sources) do
          if update and installed[source.id] then selected[#selected + 1] = source end
          if source.recommended and source.format == "devdocs" and (not update or installed.standard) then
            local latest = common.merge(source, { slot = "standard" })
            selected[#selected + 1] = latest
          elseif not update and source.recommended then
            selected[#selected + 1] = source
          end
        end
        if #selected > 0 then return self:install(language, selected) end
        if update then return core.error("Ctags: no matching source for installed %s libraries", language) end
      end
      if core.active_view == view then self:choose(view, language, sources) end
    end
    if update then
      for id in pairs(installed) do
        if id:match("^wiki%-") then return geany_sources(language, select_sources) end
      end
    end
    select_sources()
  end)
end

function Libraries:remove(view)
  local db = self:get(view.doc)
  if not db or not next(db.installed) then return core.log("No downloaded Ctags libraries here") end
  local language, choices = db.language, {}
  if self.busy[language] then return end
  for id in pairs(db.installed) do choices[#choices + 1] = { name = id .. ".tags" } end
  picker("Remove library for " .. language, choices, function(item)
    local ok, err = os.remove(self:directory(language) .. PATHSEP .. item.name)
    if not ok then return core.error("Ctags: %s", err) end
    self.databases[language] = nil
    self:load(language, db.syntax)
    core.log("Removed %s from %s libraries", item.name, language)
  end)
end

return Libraries
