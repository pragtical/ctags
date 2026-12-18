local core = require "core"
local common = require "core.common"
local json = require "core.json"
local Storage = require "plugins.ctags.storage"

-- Project tag files contain real source addresses. Keep disk snapshots
-- separate from editor buffers, sharing their tag objects with the index.
local Project = {}
Project.__index = Project
local subdir = ".pragtical" .. PATHSEP .. "ctags"
local header = '!_TAG_FILE_FORMAT\t2\t/extended format/\n'
  .. '!_TAG_FILE_SORTED\t0\t/unsorted/\n'
  .. '!_TAG_PROGRAM_NAME\tpragtical-ctags\t/project index/\n'
  .. '!_TAG_OUTPUT_MODE\tu-ctags\t/Universal Ctags/\n'
  .. '!_TAG_OUTPUT_FILESEP\tslash\t/path separator/\n'

function Project.generated(relative)
  return relative == subdir or relative:sub(1, #subdir + 1) == subdir .. PATHSEP
end

local function stamp(info)
  return info and string.format("%d:%.17g", info.size, info.modified)
end

local function escape(text)
  if not text:find("[\\%c]") then return text end
  return (text:gsub("[\\%c]", function(c) return string.format("\\x%02x", c:byte()) end))
end

local function unescape(text)
  if not text:find("\\", 1, true) then return text end
  return (text:gsub("\\x(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
end

local function filename(language)
  return Storage.language_key(language) .. ".tags"
end

function Project.new(root, options)
  local dir = root .. PATHSEP .. subdir
  return setmetatable({
    root = root, dir = dir, manifest = dir .. PATHSEP .. "files.index",
    key = json.encode({ 2, options.command, options.extra_args }),
    files = {}, stamps = {}, previous = {}, languages = {}, dirty = {}
  }, Project)
end

-- Store optional fields in extended tags form, including the declaration
-- used by hover. Numeric addresses avoid interpreting source text as commands.
local function serialize(tag, path, reference)
  local row = escape(tag.name) .. "\t../../" .. path .. "\t" .. tag.line
    .. ';"\tkind:' .. escape(tag.kind) .. "\tlanguage:" .. escape(tag.language)
  if tag.last then row = row .. "\tend:" .. tag.last end
  if tag.scope then row = row .. "\tscope:" .. escape(tag.scope_kind or "namespace")
    .. ":" .. escape(tag.scope) end
  if tag.signature then row = row .. "\tsignature:" .. escape(tag.signature) end
  if tag.typeref then row = row .. "\ttyperef:typename:" .. escape(tag.typeref) end
  if tag.access then row = row .. "\taccess:" .. escape(tag.access) end
  if tag.inherits then row = row .. "\tinherits:" .. escape(tag.inherits) end
  if tag.declaration then row = row .. "\tdeclaration:" .. escape(tag.declaration) end
  if reference then row = row .. "\textras:reference\troles:" .. escape(tag.roles or "ref") end
  return row .. "\n"
end

local function read_record(self, row, language)
  local name, path, line, kind, fields = row:match('^([^\t]+)\t%.%./%.%./([^\t]+)\t(%d+);"\tkind:([^\t]+)\t(.*)$')
  assert(name, "Invalid project tag")
  path = unescape(path)
  if PATHSEP ~= "/" then path = path:gsub("/", PATHSEP) end
  local file = self.files[path]
  if not file then
    local absolute = self.root .. PATHSEP .. path
    file = { path = absolute, filename = absolute, tags = {}, references = {}, languages = {}, sorted = true }
    self.files[path] = file
  end
  file.languages[language] = true
  local tag = { name = unescape(name), path = file.path, line = tonumber(line),
    kind = unescape(kind), language = language }
  for key, value in fields:gmatch("(%w+):([^\t]+)") do
    if key == "end" then tag.last = tonumber(value)
    elseif key == "scope" then tag.scope_kind, tag.scope = unescape(value):match("^([^:]+):(.+)$")
    elseif key == "typeref" then tag.typeref = unescape(value):gsub("^typename:", "")
    elseif key == "signature" or key == "access" or key == "inherits"
      or key == "declaration" or key == "roles" then tag[key] = unescape(value) end
  end
  local tags = tag.roles and file.references or file.tags
  if #tags > 0 and tags[#tags].line > tag.line then file.sorted = false end
  tags[#tags + 1] = tag
end

-- Only files encountered during a fresh directory walk can enter the live
-- index. Never open a source path obtained from a project cache.
function Project:load(checkpoint, force)
  local input = io.open(self.manifest, "rb")
  if not input then return end
  local ok, err = pcall(function()
    local meta = json.decode(input:read("*l"))
    if type(meta) ~= "table" or type(meta.languages) ~= "table" then return end
    for language, expected in pairs(meta.languages) do
      assert(type(language) == "string" and #language > 0 and #language < 128)
      if force or meta.key ~= self.key then
        self.dirty[language], self.changed = true, true
      end
      local path = self.dir .. PATHSEP .. filename(language)
      assert(stamp(system.get_file_info(path)) == expected, "Tag file changed")
    end
    if force or meta.key ~= self.key then return end
    local n = 0
    for row in input:lines() do
      local signature, relative = row:match("^([^\t]+)\t(.+)$")
      self.previous[unescape(relative)] = signature
      n = n + 1
      if n % 128 == 0 then checkpoint() end
    end
    input:close()
    input = nil
    for language in pairs(meta.languages) do
      input = assert(io.open(self.dir .. PATHSEP .. filename(language), "rb"))
      assert(input:read(#header) == header, "Invalid tag file header")
      for line in input:lines() do
        read_record(self, line, language)
        n = n + 1
        if n % 128 == 0 then checkpoint() end
      end
      input:close()
      input = nil
    end
    self.languages = meta.languages
  end)
  if input then input:close() end
  if not ok then
    self.files, self.previous = {}, {}
    core.log_quiet("Rebuilding project tags for %s: %s", self.root, err)
  end
end

local function changed(self, relative)
  local old = self.files[relative]
  if old then
    for language in pairs(old.languages) do self.dirty[language] = true end
    self.files[relative] = nil
  end
  self.changed = true
end

function Project:lookup(relative, info)
  local previous = self.previous[relative] or self.stamps[relative]
  self.previous[relative] = nil
  if previous and previous == stamp(info) then
    self.stamps[relative] = previous
    return true, self.files[relative]
  end
  if previous then changed(self, relative) end
  return false
end

function Project:record(file)
  local relative = file.path:sub(#self.root + 2)
  local info = system.get_file_info(file.path)
  changed(self, relative)
  self.stamps[relative] = nil
  if file.failed or not info or file.stamp ~= stamp(info) then return end
  self.stamps[relative] = file.stamp
  if #file.tags > 0 or #file.references > 0 then self.files[relative] = file end
  for language in pairs(file.languages) do self.dirty[language] = true end
end

function Project:source(path, info)
  return { path = path, filename = path, project = self, stamp = stamp(info) }
end

-- Publish the manifest last. A partial update invalidates the old manifest
-- through the tag file stamps and is rebuilt on the next launch.
function Project:flush(checkpoint)
  for relative in pairs(self.previous) do changed(self, relative) end
  self.previous = {}
  if not self.changed or self.disabled then return end
  local pending = {}
  local function output(path)
    local temp = core.temp_filename(".part", self.dir)
    local handle = assert(io.open(temp, "wb"))
    pending[path] = { temp = temp, handle = handle }
    return handle
  end
  local function publish(path)
    local item = pending[path]
    assert(item.handle:close())
    item.handle = nil
    assert(Storage.replace(item.temp, path))
    pending[path] = nil
  end
  local ok, err = pcall(function()
    local n = 0
    if not system.get_file_info(self.dir) then assert(common.mkdirp(self.dir)) end
    local streams = {}
    for language in pairs(self.dirty) do
      local path = self.dir .. PATHSEP .. filename(language)
      local handle = output(path)
      assert(handle:write(header))
      streams[language] = handle
    end
    for relative, file in pairs(self.files) do
      local path = escape(PATHSEP == "/" and relative or relative:gsub("\\", "/"))
      for _, group in ipairs { file.tags, file.references } do
        for _, tag in ipairs(group) do
          local handle = streams[tag.language]
          if handle then assert(handle:write(serialize(tag, path, group == file.references))) end
          n = n + 1
          if n % 128 == 0 then checkpoint() end
        end
      end
    end
    for language in pairs(streams) do
      local path = self.dir .. PATHSEP .. filename(language)
      publish(path)
      self.languages[language] = stamp(system.get_file_info(path))
    end
    local manifest = output(self.manifest)
    assert(manifest:write(json.encode({ key = self.key, languages = self.languages }), "\n"))
    for path, signature in pairs(self.stamps) do
      assert(manifest:write(signature, "\t", escape(path), "\n"))
      n = n + 1
      if n % 128 == 0 then checkpoint() end
    end
    publish(self.manifest)
    self.changed, self.dirty = false, {}
  end)
  if not ok then
    for _, item in pairs(pending) do
      if item.handle then item.handle:close() end
      os.remove(item.temp)
    end
    self.disabled = true
    core.warn("Ctags could not save project tags in %s: %s", self.dir, err)
  end
end

return Project
