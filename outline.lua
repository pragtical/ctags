local core = require "core"
local command = require "core.command"
local keymap = require "core.keymap"
local Icons = require "plugins.ctags.icons"
local DocView = require "core.docview"
local Widget = require "widget"
local TreeList = require "widget.treelist"
local TextBox = require "widget.textbox"
local Index = require "plugins.ctags.index"

local Outline = Widget:extend()

-- Some parsers (notably Lua) emit scopes that don't have their own tags.
-- Group these under a synthetic row and keep real overloads as separate rows.
function Outline.items(tags)
  local roots, scopes = {}, {}
  for _, tag in ipairs(tags) do
    local items, path = roots, ""
    if tag.scope then
      local parent
      for name in tag.scope:gmatch("[^.:/]+") do
        path = path .. "." .. name
        parent = scopes[path]
        if not parent then
          parent = { name = name, label = name, kind = "scope", expanded = true }
          items[#items + 1] = parent
          scopes[path] = parent
        end
        parent.childs = parent.childs or {}
        items = parent.childs
      end
      -- Ctags only identifies the kind of the immediate parent.
      if parent and parent.kind == "scope" then parent.kind = Index.scope_kind(tag) end
    end
    path = path .. "." .. tag.name
    local item = scopes[path]
    if not item or item.data then
      item = { name = tag.name, expanded = true }
      items[#items + 1] = item
      scopes[path] = item
    end
    item.data = tag
    item.label = tag.name .. (tag.signature or "")
    item.tooltip = Index.detail(tag)
  end
  return roots
end

function Outline:new(workspace, jump)
  Outline.super.new(self, nil, false)
  self.workspace, self.name = workspace, "Ctags Symbols"
  self.border.width = 0
  self.panel_width = 260 * SCALE
  self:set_size(self.panel_width)
  self.filter = TextBox(self, "", "Filter symbols or kinds", { clearable = true })
  self.tree = TreeList(self)
  self.tree.border.width = 0
  self.filter.on_change = function(_, text)
    self:apply_filter(text)
  end
  self.tree.on_item_click = function(tree, item, button)
    if button ~= "left" then return end
    if not item.data then tree:toggle_expand(nil, item) return end
    self:unfocus()
    jump(item.data)
  end
  self.tree.get_item_icon = function(_, item, active, hovered)
    return Icons.tree(item.data or item, active or hovered)
  end
  self:hide()
  core.root_view:get_active_node_default():split("right", self, { x = true }, true)
  if workspace.options.show_symbols then self:show() end
  local function focused()
    return core.active_view == self or core.active_view == self.tree
      or core.active_view == self.filter.textview
  end
  command.add(focused, {
    ["ctags-tree:unfocus"] = function() self:unfocus() end,
    ["ctags-tree:cycle-focus"] = function()
      self:swap_active_child(core.active_view == self.filter.textview and self.tree or self.filter)
    end
  })
  keymap.add {
    ["escape"] = "ctags-tree:unfocus",
    ["tab"] = "ctags-tree:cycle-focus", ["shift+tab"] = "ctags-tree:cycle-focus"
  }
end

function Outline:apply_filter(text)
  self.tree:filter(text ~= "" and function(_, item)
    return system.fuzzy_match(item.label, text)
      or (item.data and system.fuzzy_match(item.data.kind, text))
  end or nil)
  self.tree.scroll.to.y = 0
end

function Outline:unfocus()
  if core.active_view ~= self and core.active_view ~= self.tree
    and core.active_view ~= self.filter.textview then return end
  self:swap_active_child()
  if self.source and core.root_view.root_node:get_node_for_view(self.source) then
    core.set_active_view(self.source)
  end
end

function Outline:toggle(focus)
  if self:is_visible() and not focus then
    self:unfocus()
    self:hide()
    self.tree:clear()
    self.source, self.document, self.file = nil, nil, nil
  else
    self:show()
    self:refresh()
    if focus then
      self:swap_active_child(self.tree)
      if not self.tree.selected_item then self.tree:move_selection(1) end
    end
  end
  core.redraw = true
end

function Outline:refresh()
  local view = core.active_view
  if view and view:is(DocView) and not view.doc.binary then
    self.source = view
  elseif self.source and not core.root_view.root_node:get_node_for_view(self.source) then
    self.source = nil
  end
  local doc = self.source and self.source.doc
  local file = doc and self.workspace.index.files[doc.abs_filename or doc]
  local scanning = self.workspace.scan ~= nil
  if self.file ~= file or self.document ~= doc or self.scanning ~= scanning then
    if self.document ~= doc then self.filter:set_text("") end
    self.file, self.document, self.line = file, doc, nil
    self.scanning = scanning
    self.tree:clear()
    self.tree.items = file and Outline.items(file.tags) or {}
    if #self.tree.items == 0 then
      self.tree.items = { { name = "", label = self.workspace.scan and "Indexing..." or "No symbols" } }
    end
    self:apply_filter(self.filter:get_text())
  end
  if not file or view ~= self.source then return end
  local line = doc:get_selection()
  if line == self.line then return end
  self.line = line
  local current, top
  for item, _, y in self.tree:each_item() do
    local tag = item.data
    if tag and tag.line <= line and (not tag.last or tag.last >= line)
      and (not current or tag.line >= current.data.line)
    then current, top = item, y end
  end
  self.tree:set_selection(current, top)
end

function Outline:set_target_size(axis, value)
  if not Outline.super.set_target_size(self, axis, value) then return false end
  if axis == "x" then self.panel_width = value end
  return true
end

function Outline:update()
  if not self:is_visible() then return false end
  -- Opening a file before the first frame can lay out a zero-width root
  -- and overwrite the locked node's size. Keep the requested width.
  if self.size.x ~= self.panel_width then self:set_size(self.panel_width) end
  self.filter:set_size(self:get_width())
  local height = self.filter:get_height()
  self.tree:set_position(0, height)
  self.tree:set_size(self:get_width(), self:get_height() - height)
  if not Outline.super.update(self) then return false end
  self:refresh()
  return true
end

return Outline
