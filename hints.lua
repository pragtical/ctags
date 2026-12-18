local core = require "core"
local common = require "core.common"
local command = require "core.command"
local config = require "core.config"
local style = require "core.style"
local View = require "core.view"
local DocView = require "core.docview"
local Context = require "plugins.ctags.context"
local Icons = require "plugins.ctags.icons"
local Index = require "plugins.ctags.index"
local Locals = require "plugins.ctags.locals"

local Hints = View:extend()

function Hints:new(workspace)
  Hints.super.new(self)
  self.workspace = workspace
  self:set_floating(true, {
    focus = "none", interactive = false, dismiss_on_escape = true,
    dismiss_on_outside_click = true, consume_outside_click = false
  })
end

function Hints:display(view, line, col, tags, mode, argument, spans)
  local rows, width, height = {}, 0, style.padding.y
  local function add(text, font, color)
    rows[#rows + 1] = { text = text, font = font, color = color }
    width = math.max(width, font:get_width(text))
    height = height + font:get_height() + style.padding.y / 2
  end
  for i = 1, math.min(3, #tags) do
    local tag = tags[i]
    local title = Index.label(tag)
    if argument then title = title .. "    ·    argument " .. argument end
    add(title, style.code_font, style.accent)
    local span = spans and spans[tag]
    if span then
      rows[#rows].parameter = span.text
      rows[#rows].offset = style.code_font:get_width(title:sub(1, span.start - 1))
    end
    if mode ~= "signature" and tag.declaration and not tag.signature then
      add(tag.declaration, style.code_font, style.text)
    end
    add(Index.detail(tag), style.font, style.dim)
  end
  if #tags > 3 then add("+" .. (#tags - 3) .. " more definitions", style.font, style.text) end
  local x, y = view:get_line_screen_position(line, col)
  local opts = self.floating_options
  opts.owner = view
  opts.anchor = { side = "top", gap = style.padding.y, target = function()
    if not view.doc.lines[line] then return end
    local left, top = view:get_line_screen_position(line, col)
    return { x = left, y = top, w = 0, h = view:get_line_height() }
  end }
  self.rows, self.mode, self.pending = rows, mode, nil
  self.line, self.col = view.doc:get_selection()
  self.change = view.doc:get_change_id()
  self.scroll_x, self.scroll_y = view.scroll.x, view.scroll.y
  self:set_floating_bounds(x, y, width + style.padding.x * 2, height + style.padding.y / 2)
  self:show_floating()
end

function Hints:update()
  local view = self.floating_options.owner
  if not view then return end
  local line, col = view.doc:get_selection()
  if core.active_view ~= view or self.line ~= line or self.col ~= col
    or self.change ~= view.doc:get_change_id()
    or (self.mode == "hover" and (view.scroll.x ~= self.scroll_x or view.scroll.y ~= self.scroll_y))
  then
    self:hide_floating()
  end
end

function Hints:on_floating_visibility_changed(visible)
  if not visible then
    self.floating_options.owner = nil
    self.floating_options.anchor = nil
  end
end

function Hints:draw()
  local x, y, w, h = self:get_floating_bounds()
  self:draw_background(style.divider)
  renderer.draw_rect(x + SCALE, y + SCALE, w - 2 * SCALE, h - 2 * SCALE, style.background3)
  y = y + style.padding.y
  for _, row in ipairs(self.rows) do
    if row.parameter then
      local left, width = x + style.padding.x + row.offset, row.font:get_width(row.parameter)
      renderer.draw_rect(left, y, width, row.font:get_height(), style.selection)
      renderer.draw_rect(left, y + row.font:get_height(), width, SCALE, style.accent)
    end
    renderer.draw_text(row.font, row.text, x + style.padding.x, y, row.color)
    y = y + row.font:get_height() + style.padding.y / 2
  end
end

local function definitions(index, query, name, receiver)
  local results = Context.definitions(index, query, name, receiver)
  if not results[1] or not results[1].library then return results end
  -- Retain overloads from the best library source for each scope.
  local tags, providers, seen = {}, {}, {}
  for _, tag in ipairs(results) do
    local scope = tag.scope or ""
    providers[scope] = providers[scope] or tag.path
    local key = scope .. "\n" .. (tag.signature or "")
    if providers[scope] == tag.path and not seen[key] then
      tags[#tags + 1], seen[key] = tag, true
    end
  end
  return tags
end

function Hints:info(view, mouse)
  local doc, index = view.doc, self.workspace.index
  local line, col
  if mouse then line, col = view:resolve_screen_position(mouse.x, mouse.y) end
  local db = self.workspace.libraries:get(doc)
  local name, start, stop, receiver, _, query = Context.symbol(index, doc, line, col, db and db.index)
  local tags
  if name then
    query = query or Context.at(index, doc, line or doc:get_selection(), col or start, db and db.index)
    local local_tag = not receiver and query.visible[name]
    tags = local_tag and { local_tag } or definitions(index, query, name, receiver)
  end
  if tags and #tags > 0 then
    line = line or doc:get_selection(true)
    if mouse then
      local x, y = view:get_line_screen_position(line, start)
      local right = view:get_line_screen_position(line, stop)
      if mouse.x < x or mouse.x > right or mouse.y < y or mouse.y > y + view:get_line_height() then
        return
      end
    end
    self:display(view, line, start, tags, mouse and "hover" or "info")
  elseif not mouse then
    core.log("Ctags could not find a definition here")
  end
end

local function active_parameter(tag, receiver, argument)
  local position, span = 0, nil
  Locals.parameters(tag.signature, function(text, start)
    if text == "*" or text == "/" then return end
    if receiver and position == 0 and (text == "self" or text == "cls") then return end
    position = position + 1
    if position == argument or text:match("^%.%.%.") or text:match("^%*") then
      span = { text = text, start = #Index.label(tag) - #tag.signature + start }
      return true
    end
  end)
  return span
end

function Hints:signature(view, automatic)
  local doc, index = view.doc, self.workspace.index
  local db = self.workspace.libraries:get(doc)
  local name, receiver, argument, query = Context.call(index, doc, db and db.index)
  if not name and not automatic then
    local word, _, _, qualifier, _, context = Context.symbol(index, doc, nil, nil, db and db.index)
    name, receiver, query = word, qualifier, context
  end
  local tags, spans, other = {}, {}, {}
  if name then
    query = query or Context.at(index, doc, nil, nil, db and db.index)
    for _, tag in ipairs(definitions(index, query, name, receiver)) do
      if tag.signature then
        spans[tag] = argument and active_parameter(tag, receiver, argument)
        local list = spans[tag] and tags or other
        list[#list + 1] = tag
      end
    end
    -- Keep the original list when signatures don't expose usable parameters.
    if #tags == 0 then tags = other end
  end
  if #tags > 0 then
    local line, col = doc:get_selection()
    self:display(view, line, col, tags, "signature", argument, spans)
  elseif not automatic then
    core.log("Ctags has no signature here")
  end
end

-- Pragtical 3.16 sorts automatic sources together and applies its display
-- limit immediately afterwards. The manual API suppresses document words.
-- Mark our rows through Autocomplete's data field, then stably group only
-- mixed lists containing those rows. Other fuzzy searches keep their order.
local source_id = {}

local function prioritize(matches, needle)
  local ranked, tagged
  for _, item in ipairs(matches) do
    local data = type(item) == "table" and rawget(item, "data")
    if type(data) == "table" and rawget(data, "source") == source_id then
      if not ranked then ranked, tagged = {}, {} end
      ranked[#ranked + 1] = item
      tagged[item.text] = true
    end
  end
  if not ranked then return matches end
  table.sort(ranked, function(a, b)
    if (a.text == needle) ~= (b.text == needle) then return a.text == needle end
    if a.data.rank ~= b.data.rank then return a.data.rank > b.data.rank end
    if #a.text ~= #b.text and needle ~= "" then return #a.text < #b.text end
    return a.text < b.text
  end)
  for _, item in ipairs(matches) do
    if not tagged[item.text] then ranked[#ranked + 1] = item end
  end
  return ranked
end

local function install_priority(ac)
  local match = common.fuzzy_match
  function common.fuzzy_match(items, needle, files)
    if files == false and (ac.map.ctags or ac.map_manually.ctags) and type(items) == "table"
      and type(items[1]) == "table" and rawget(items[1], "text") then
      return prioritize(match(items, needle, files), needle)
    end
    return match(items, needle, files)
  end
end

-- Register only the matching prefix before Pragtical refreshes its popup.
function Hints:complete(view, manual)
  local ac = self.autocomplete
  if not ac then return end
  ac.map.ctags = nil
  if not manual and not self.workspace.options.autocomplete then return end
  local partial, line, start = ac.get_partial_symbol()
  local index, doc = self.workspace.index, view.doc
  local db = self.workspace.libraries:get(doc)
  local path = doc.abs_filename or doc
  local include = db and next(db.headers)
    and doc.lines[line]:sub(1, start - 1):match('^%s*#%s*include%s*[<"]$')
  local previous = doc.lines[line]:sub(math.max(1, start - 1), start - 1)
  local variable = previous == "$"
  local short = not manual and #partial < config.plugins.autocomplete.min_len
  if short and not variable and not include and not previous:find("[.:>]") then return end
  local query = Context.at(index, doc, line, start, db and db.index)
  local receiver = Context.receiver(index, doc, line, start, db and db.index, query)
  query.receiver = receiver
  local project_member = index:has_members(receiver, query)
  local library_member = db and not query.module and db.index:has_members(receiver)
  local contextual = include or project_member or library_member
  if short and not contextual and not variable then return end
  local items, has_locals = {}, false
  if include then
    for name, item in pairs(db.headers) do
      if name:sub(1, #partial) == partial then
        items[name] = { tag = item.tag, desc = item.desc }
      end
    end
  else
    if not short or contextual then
      if project_member or not library_member then
        items = index:complete(partial, path, receiver, query)
      end
      if db and (library_member or not project_member) then
        for name, item in pairs(db.index:complete(partial, nil, receiver)) do
          local kind = item.tag.kind
          if not items[name] or (items[name].inferred and not item.inferred)
            or (not receiver and item.tag.library == "Built-ins"
              and (kind == "keyword" or kind == "literal") and items[name].tag.path ~= path)
          then items[name] = item end
        end
      end
    end
    if not receiver then
      local needle = partial:lower()
      for name, tag in pairs(query.visible) do
        if name:sub(1, #needle):lower() == needle then
          items[name] = { tag = tag, rank = 300 - math.min(80, line - tag.line),
            desc = "#" .. tag.line .. "  " .. (tag.declaration or Index.label(tag)) }
          has_locals = true
        end
      end
    end
  end
  -- Accepting a fully typed name should close the popup without an edit.
  -- If the caret is in the middle, advance over the remaining suffix.
  if #doc.selections == 4 and not doc:has_selection() then
    local _, col = doc:get_selection()
    local word, first, stop = Context.symbol(index, doc, line, col, db and db.index, query)
    if first == start and items[word] then
      items[word].onselect = function()
        if core.active_view ~= view or doc.lines[line]:sub(first, stop - 1) ~= word then return false end
        if stop > col then doc:set_selection(line, stop) end
        return true
      end
    end
  end
  for _, item in pairs(items) do
    item.data = { source = source_id, rank = item.rank or 100 }
  end
  Icons.decorate(ac, items)
  local filename = (doc.filename or ""):gsub("(%W)", "%%%1")
  local source = { name = "ctags", items = items, files = "^" .. filename .. "$" }
  if manual or has_locals or (contextual and partial == "") then
    if next(items) then
      ac.complete(source)
    elseif manual then
      command.perform("autocomplete:open")
    end
  elseif ac.map_manually.ctags then
    ac.add(source, true)
  elseif next(items) then
    ac.add(source)
  end
end

function Hints.install(hints)
  if config.plugins.autocomplete ~= false then
    hints.autocomplete = require "plugins.autocomplete"
    install_priority(hints.autocomplete)
  end
  local input = DocView.on_text_input
  function DocView:on_text_input(text)
    local result = input(self, text)
    if self:is(DocView) and self == core.active_view and not self.doc.binary and not self.doc.lsp_open then
      hints.pending = nil
      hints:complete(self, false)
      if hints.workspace.options.signature_help
        and (text:find("[%(%,%)]") or (hints.floating_visible and hints.mode == "signature"))
      then
        hints:signature(self, true)
      end
    end
    return result
  end

  local moved = DocView.on_mouse_moved
  function DocView:on_mouse_moved(x, y, ...)
    if self:is(DocView) and core.active_view == self and hints.workspace.options.mouse_hover
      and not self.doc.lsp_open and not core.root_view.grab
    then
      hints.pending = { x = x, y = y, view = self, time = system.get_time() }
      core.request_update(0.5)
    end
    if hints.mode == "hover" then hints:hide_floating() end
    return moved(self, x, y, ...)
  end

  local left = DocView.on_mouse_left
  function DocView:on_mouse_left(...)
    hints.pending = nil
    if hints.mode == "hover" then hints:hide_floating() end
    return left(self, ...)
  end

  local update = DocView.update
  function DocView:update(...)
    local result = update(self, ...)
    local pending = hints.pending
    if pending and pending.view == self and system.get_time() - pending.time >= 0.5 then
      hints.pending = nil
      if core.active_view == self and not hints.floating_visible
        and not core.root_view:get_floating_view_at(pending.x, pending.y)
        and not (hints.autocomplete and hints.autocomplete.is_open())
      then hints:info(self, pending) end
    end
    return result
  end
end

return Hints
