local core = require "core"
local common = require "core.common"
local DocView = require "core.docview"
local Context = require "plugins.ctags.context"

local Navigation = {}
Navigation.__index = Navigation

function Navigation.new(workspace)
  return setmetatable({ workspace = workspace, history = {} }, Navigation)
end

local function document(path)
  for _, doc in ipairs(core.docs) do
    if doc == path or doc.abs_filename == path then return doc end
  end
  if type(path) == "string" then
    local info = system.get_file_info(path)
    if info and info.type == "file" then return core.open_doc(path) end
  end
end

function Navigation:jump(tag, back)
  local doc = document(tag.path)
  if not doc then
    core.log("Ctags destination is no longer available. Rebuild the index to refresh it.")
    return
  end
  local source = core.active_view
  if not back and source:is(DocView) then
    local line, col = source.doc:get_selection()
    self.history[#self.history + 1] = { path = source.doc.abs_filename or source.doc, line = line, col = col }
    if #self.history > 100 then table.remove(self.history, 1) end
  end
  local view = core.root_view:open_doc(doc)
  local line = math.min(tag.line, #doc.lines)
  local col = tag.col or Context.column(doc.lines[line], tag.name)
  doc:set_selection(line, col)
  view:scroll_to_line(line, true, true, col)
  core.redraw = true
end

function Navigation:back()
  local target = table.remove(self.history)
  if target then self:jump(target, true) end
end

function Navigation:pick(title, tags)
  local workspace = self.workspace
  if tags and #tags == 0 then
    core.log(workspace.scan and "Ctags is still indexing" or "Ctags found no matching symbols")
    return
  end
  local prompt = core.command_view
  local serial, ready, searching = 0, nil, false
  local function suggest(text)
    serial = serial + 1
    if ready then return ready end
    local index = workspace.index
    if tags or text == "" or index.count < 15000 then
      searching = false
      return index:search(text, tags)
    end
    -- Return control to the prompt while a large workspace is searched.
    -- Only the newest query for this particular prompt can publish results.
    local id = serial
    searching = true
    core.add_thread(function()
      local function current()
        return id == serial and prompt.state.suggest == suggest and workspace.index == index
      end
      if not current() then return end
      local deadline = system.get_time() + 0.004
      local results = index:search(text, nil, function()
        if system.get_time() >= deadline then
          coroutine.yield(0)
          deadline = system.get_time() + 0.004
        end
        return current()
      end)
      if current() then
        ready, searching = results, false
        prompt:update_suggestions(text)
        ready, core.redraw = nil, true
      end
    end)
    return {}
  end
  prompt:enter(title, {
    typeahead = false, suggest = suggest,
    validate = function(_, item) return item ~= nil end,
    submit = function(_, item) self:jump(item.tag) end
  })
  if not tags and workspace.scan then
    core.add_thread(function()
      while prompt.state.suggest == suggest and workspace.scan do
        coroutine.yield(0.4)
        if prompt.state.suggest == suggest and (not searching or not workspace.scan) then
          local selected = prompt.suggestions[prompt.suggestion_idx]
          prompt:update_suggestions()
          for i, item in ipairs(prompt.suggestions) do
            if selected and item.tag == selected.tag then prompt.suggestion_idx = i break end
          end
          core.redraw = true
        end
      end
    end)
  end
end

function Navigation:definition(doc, mode, line, col)
  local index = self.workspace.index
  local name, _, stop, receiver, reference, query = Context.symbol(index, doc, line, col)
  if not name then core.log("Place the cursor on a symbol") return end
  local path = doc.abs_filename or doc
  query = query or Context.at(index, doc, line or doc:get_selection(), stop)
  if not mode and not receiver and query.visible[name] then
    return self:jump(query.visible[name])
  end
  local tags = index:definitions(name, path, receiver, query)
  if not mode and reference and reference.kind == "header" and #tags == 0 then
    -- Only offer files already indexed in the workspace. Prefer a quoted
    -- include relative to this file when its exact target exists.
    local suffix = "/" .. name:gsub("\\", "/")
    local dir = doc.abs_filename and common.dirname(doc.abs_filename)
    local local_path
    if dir then
      local ok, resolved = pcall(common.normalize_path, dir .. PATHSEP .. name)
      if ok then local_path = resolved end
    end
    local function matches(target)
      return target == local_path or target:sub(-#suffix):gsub("\\", "/") == suffix
    end
    local function add(target)
      tags[#tags + 1] = { name = name, kind = "header", path = target, line = 1, col = 1 }
    end
    for target in pairs(index.files) do
      if type(target) == "string" and matches(target) then add(target) end
    end
    -- Empty headers and headers with no recognized definitions still have
    -- a verified path in the project manifest.
    for root, project in pairs(self.workspace.projects) do
      for relative in pairs(project.stamps) do
        if relative:sub(-#name):gsub("\\", "/") == name:gsub("\\", "/") then
          local target = root .. PATHSEP .. relative
          if not index.files[target] and matches(target) then add(target) end
        end
      end
    end
    if reference.roles == "local" then
      for _, tag in ipairs(tags) do
        if tag.path == local_path then tags = { tag } break end
      end
    end
  end
  if mode == "type" then
    local typename = Context.type_of(index, query, name, receiver) or index:type_of(name, path)
    tags = typename and index:definitions(typename, path, nil, query) or {}
  elseif mode == "implementation" then
    local binding = not receiver and query.imports[name]
    local results = index:implementations(binding and binding.name or name, path)
    if #results == 0 then
      for _, tag in ipairs(tags) do
        if tag.kind ~= "prototype" and tag.kind ~= "declaration" then
          results[#results + 1] = tag
        end
      end
    end
    tags = results
  end
  if #tags == 1 then
    self:jump(tags[1])
  else
    self:pick("Ctags · " .. name, tags)
  end
end

function Navigation:references(doc, mode)
  local name = Context.symbol(self.workspace.index, doc)
  if not name then core.log("Place the cursor on a symbol") return end
  if mode == "tagged" then
    self:pick("Tagged references to " .. name, self.workspace.index:references(name))
    return
  end
  local search = require "plugins.projectsearch"
  if mode == "rename" then
    core.command_view:enter("Preview whole-word replacement of " .. name, {
      text = name, select_text = true,
      validate = function(text) return text ~= "" and text ~= name end,
      submit = function(text) search.search_plain(name, nil, false, true, text) end
    })
  else
    search.search_plain(name, nil, false, true)
  end
end

return Navigation
