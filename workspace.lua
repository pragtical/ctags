local core = require "core"
local common = require "core.common"
local config = require "core.config"
local Client = require "plugins.ctags.client"
local Index = require "plugins.ctags.index"
local Libraries = require "plugins.ctags.libraries"
local Project = require "plugins.ctags.project"

local Workspace = {}
Workspace.__index = Workspace

function Workspace.new(options)
  local self = setmetatable({ options = options }, Workspace)
  self.libraries = Libraries.new(self)
  self:rebuild()
  return self
end

local function project_paths()
  local paths = {}
  for _, project in ipairs(core.projects) do
    paths[#paths + 1] = project.path
  end
  return paths
end

-- Yield during traversal too, even if most entries are ignored. Don't follow
-- directory symlinks (a project can contain a link to its own parent).
local function scan(workspace, force)
  local roots, rules, limit, projects = workspace.roots, workspace.rules, workspace.limit, workspace.projects
  local batch, seen = {}, {}
  local deadline = system.get_time() + 0.004
  local function checkpoint()
    if #batch >= 128 or system.get_time() >= deadline then
      coroutine.yield(batch)
      batch, deadline = {}, system.get_time() + 0.004
    end
  end
  for _, root in ipairs(roots) do
    local project = projects[root]
    if project then project:load(checkpoint, force) end
    local dirs = { "" }
    while #dirs > 0 do
      local relative = table.remove(dirs)
      local directory = root .. PATHSEP .. relative
      if not seen[directory] then
        seen[directory] = true
        for _, name in ipairs(system.list_dir(directory) or {}) do
          local path = directory .. name
          local info = system.get_file_info(path)
          local rel = relative .. name
          if info and not Project.generated(rel) and not common.match_ignore_rule(rel, info, rules) then
            if info.type == "dir" and not info.symlink then
              dirs[#dirs + 1] = relative .. name .. PATHSEP
            elseif info.type == "file" and info.size < limit then
              if project then
                local hit, file = project:lookup(rel, info)
                if hit then
                  workspace.cached = workspace.cached + 1
                  if file then
                    batch[#batch + 1] = { path = path, cached = true, result = file }
                  end
                else
                  batch[#batch + 1] = project:source(path, info)
                end
              else
                batch[#batch + 1] = { path = path, filename = path }
              end
            end
          end
          checkpoint()
        end
      end
    end
  end
  if #batch > 0 then coroutine.yield(batch) end
end

function Workspace:rebuild(force)
  if self.client then self.client:close() end
  self.client, self.error, self.local_args, self.kinds = nil, nil, nil, nil
  self.index, self.open, self.scanned = Index.new(), {}, 0
  self.skipped, self.recovered = 0, 0
  self.libraries.databases = {}
  self.restore, self.saved = {}, {}
  self.roots = project_paths()
  self.projects, self.cached, self.save_due = {}, 0, nil
  self.project_tags = self.options.project_tags
  if self.project_tags then
    for _, root in ipairs(self.roots) do self.projects[root] = Project.new(root, self.options) end
  end
  self.rules = core.get_ignore_file_rules()
  self.limit = config.file_size_limit * 1e6
  self.scan = coroutine.wrap(function() scan(self, force) end)
  core.redraw = true
end

function Workspace:projects_changed()
  if self.project_tags ~= self.options.project_tags then return true end
  if #self.roots ~= #core.projects then return true end
  for i, project in ipairs(core.projects) do
    if project.path ~= self.roots[i] then return true end
  end
  return false
end

-- A closed or renamed buffer may have shadowed a file we never read on disk.
function Workspace:include(path)
  if type(path) ~= "string" then return false end
  local info = system.get_file_info(path)
  if not info or info.type ~= "file" or info.size >= self.limit then return false end
  for _, root in ipairs(self.roots) do
    if common.path_belongs_to(path, root) then
      local rel = path:sub(#root + 2)
      if Project.generated(rel) then return false end
      local ignored = common.match_ignore_rule(rel, info, self.rules)
      local parent = common.dirname(rel)
      while parent and not ignored do
        ignored = common.match_ignore_rule(parent, { type = "dir" }, self.rules)
        parent = common.dirname(parent)
      end
      if not ignored then return true, self.projects[root], info end
    end
  end
  return false
end

-- Poll the document change IDs, which also cover undo, reload and save-as.
-- Open buffers take precedence over the disk queue. Keep the previous result
-- available for navigation until a complete replacement has arrived.
function Workspace:documents()
  local now, open, batch = system.get_time(), {}, {}
  local bytes, language = 0, nil
  for _, doc in ipairs(core.docs) do
    if not doc.binary and (doc.abs_filename or doc.suggested_extension or doc.ctags_language) then
      local path = doc.abs_filename or doc
      local filename = doc.abs_filename or doc:get_name()
      local state = self.open[path]
      local dirty, id = doc:is_dirty(), doc:get_change_id()
      if not state or state.doc ~= doc or state.filename ~= filename
        or state.id ~= id or state.dirty ~= dirty or state.language ~= doc.ctags_language
      then
        if self.project_tags and not dirty and (not state or state.id ~= id or state.dirty)
          and self:include(path) then
          self.saved[path] = true
        end
        local delay = state and dirty and state.language == doc.ctags_language
          and self.options.update_delay or 0
        state = { doc = doc, filename = filename, id = id, dirty = dirty,
          language = doc.ctags_language, due = now + delay }
      end
      open[path] = state
      if state.due and now >= state.due and bytes < 2e6
        and (#batch == 0 or language == state.language)
      then
        state.due = nil
        local text = table.concat(doc.lines)
        if #text < self.limit then
          bytes, language = bytes + #text, state.language
          batch[#batch + 1] = { path = path, filename = filename, text = text, state = state }
        else
          self.index:replace(path, nil)
        end
      end
    end
  end
  for path in pairs(self.open) do
    if not open[path] then
      self.index:replace(path, nil)
      if self:include(path) then self.restore[path] = true end
    end
  end
  self.open = open
  if not self.scan then
    for path in pairs(self.saved) do
      self.restore[path], self.saved[path] = true, nil
    end
  end
  if #batch == 0 then
    for path in pairs(self.restore) do
      local include, project, info = self:include(path)
      if include then
        local hit, file
        if project and not self.scan then hit, file = project:lookup(path:sub(#project.root + 2), info) end
        if hit then
          if file and not open[path] then self.index:replace(path, file) end
        else
          batch[#batch + 1] = project and project:source(path, info) or { path = path, filename = path }
        end
      end
      self.restore[path] = nil
      if #batch >= 128 then break end
    end
  end
  return batch, language
end

function Workspace:flush()
  local index = self.index
  local deadline = system.get_time() + 0.004
  local function checkpoint()
    if system.get_time() >= deadline then
      coroutine.yield(0)
      if index ~= self.index then error("Project changed", 0) end
      deadline = system.get_time() + 0.004
    end
  end
  self.save_due = nil
  for _, project in pairs(self.projects) do
    project:flush(checkpoint)
    if index ~= self.index then return false end
  end
  return true
end

-- Keep completed responses when a parser exits. Retry just the interrupted
-- request without embedded parsers, then resume the original batch.
function Workspace:generate(batch, language, cancelled)
  local local_args
  if batch[1].state then
    if not self.local_args then
      local kinds, args = Client.kinds(self.options)
      if cancelled() then return false end
      self.kinds, self.local_args = kinds, args
    end
    local_args = self.local_args
  end
  if self.client and (self.client.language ~= language or self.client.local_options ~= local_args) then
    self.client:close()
    self.client = nil
  end
  local first, retry = 1, false
  while first <= #batch do
    self.client = self.client or Client.start(self.options, language, retry, local_args)
    local client = self.client
    local ok, err, current = client:generate(batch, cancelled, first, retry and first or #batch)
    if ok == false or cancelled() then return false end
    self.last_run = system.get_time()
    if client.warning then
      core.log_quiet("Ctags: %s", client.warning)
      client.warning = nil
    end
    if ok and not retry then return true end
    client:close()
    self.client = nil
    if not client.version then error(err, 0) end
    if retry then
      local file = batch[first]
      if ok then
        self.recovered = self.recovered + 1
        core.log_quiet("Ctags indexed %s without guest parsers", file.filename)
      else
        file.failed, file.text = true, nil
        self.skipped = self.skipped + 1
        core.warn("Ctags skipped %s: %s", file.filename, err)
      end
      first, retry = first + 1, false
    else
      first, retry = current, true
    end
  end
  return true
end

function Workspace:step()
  if self:projects_changed() then self:rebuild() end
  if self.error then return 0.5 end

  local batch, language = self:documents()
  if #batch == 0 and self.scan then
    local files = self.scan()
    if files then
      local index = self.index
      local deadline = system.get_time() + 0.004
      for _, file in ipairs(files) do
        if file.cached then
          if not self.open[file.path] then
            index:replace(file.path, file.result)
            if system.get_time() >= deadline then
              coroutine.yield(0)
              if index ~= self.index then return 0 end
              deadline = system.get_time() + 0.004
            end
          end
        elseif file.project or not self.open[file.path] then batch[#batch + 1] = file end
      end
    else
      if not self:flush() then return 0 end
      self.scan = nil
      core.log_quiet("Ctags indexed %d symbols · %d cached files", self.index.count, self.cached)
      core.redraw = true
    end
  end
  if #batch == 0 then
    if self.scan then return 0 end
    if self.save_due and system.get_time() >= self.save_due then self:flush() end
    if self.client and system.get_time() - self.last_run > 5 then
      self.client:close()
      self.client = nil
    end
    return 0.15
  end

  local index = self.index
  local function cancelled() return index ~= self.index end
  if not self:generate(batch, language, cancelled) then return 0 end
  local deadline = system.get_time() + 0.004
  for _, file in ipairs(batch) do
    local state = file.state
    file.state = nil
    if state then file.buffer = true end
    if file.project then
      file.project:record(file)
      file.project, file.stamp = nil, nil
      if not self.scan then self.save_due = system.get_time() + 0.5 end
    end
    if not file.failed and ((not state and not self.open[file.path]) or (state and state.id == state.doc:get_change_id()
      and state.language == state.doc.ctags_language
      and file.path == (state.doc.abs_filename or state.doc))) then
      -- The project manifest already records paths for files with no tags.
      -- Avoid retaining thousands of empty tag and reference tables.
      if state or not self.project_tags or #file.tags > 0 or #file.references > 0 then
        index:replace(file.path, file)
      else
        index:replace(file.path, nil)
      end
      if state then
        self.libraries:load(state.language or file.language, not state.language and state.doc.syntax)
      end
    end
    if system.get_time() >= deadline then
      coroutine.yield(0)
      if cancelled() then return 0 end
      deadline = system.get_time() + 0.004
    end
  end
  self.scanned = self.scanned + #batch
  core.redraw = true
  return 0
end

function Workspace:run()
  while true do
    local ok, delay = pcall(self.step, self)
    if not ok then
      if self.client then self.client:close() end
      self.client, self.scan, self.error = nil, nil, tostring(delay)
      core.error("Ctags: %s. Check Universal Ctags and run Ctags: Rebuild Index.", self.error)
      delay = 0.5
    end
    coroutine.yield(delay)
  end
end

return Workspace
