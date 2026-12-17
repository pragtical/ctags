-- mod-version:3.16
local core = require "core"
local common = require "core.common"
local config = require "core.config"
local command = require "core.command"
local keymap = require "core.keymap"
local style = require "core.style"
local DocView = require "core.docview"
local StatusView = require "core.statusview"
local Client = require "plugins.ctags.client"
local Workspace = require "plugins.ctags.workspace"
local Navigation = require "plugins.ctags.navigation"
local Hints = require "plugins.ctags.hints"
local Outline = require "plugins.ctags.outline"
local default_command = Client.default_command()
local outline

config.plugins.ctags = common.merge({
  command = default_command, extra_args = {}, update_delay = 0.4,
  autocomplete = true, signature_help = true, mouse_hover = true,
  project_tags = true, show_symbols = true, offer_libraries = true, libraries = {}, registry = {},
  config_spec = {
    name = "Universal Ctags",
    { label = "Executable", path = "command", type = "string", default = default_command,
      description = "Universal Ctags executable. Rebuild the index after changing it." },
    { label = "Update delay", path = "update_delay", type = "number", default = 0.4,
      min = 0, max = 10, step = 0.1, description = "Seconds to wait after editing a buffer." },
    { label = "Automatic completion", path = "autocomplete", type = "toggle", default = true },
    { label = "Automatic signature help", path = "signature_help", type = "toggle", default = true },
    { label = "Mouse hover", path = "mouse_hover", type = "toggle", default = true },
    { label = "Show Symbols Panel", path = "show_symbols", type = "toggle", default = true,
      description = "Show the current document's symbols in the right sidebar at startup.",
      on_apply = function(visible)
        if outline and visible ~= outline:is_visible() then outline:toggle() end
      end },
    { label = "Save project tag files", path = "project_tags", type = "toggle", default = true,
      description = "Reuse per-language files in .pragtical/ctags when reopening a project." },
    { label = "Offer standard library downloads", path = "offer_libraries", type = "toggle", default = true }
  }
}, config.plugins.ctags)

local workspace = Workspace.new(config.plugins.ctags)
local libraries = workspace.libraries
local navigation = Navigation.new(workspace)
local hints = Hints(workspace)
outline = Outline(workspace, function(tag) navigation:jump(tag) end)
hints:install()
core.add_thread(function() workspace:run() end)

local function editor()
  local view = core.active_view
  return view and view:is(DocView) and not view.doc.binary, view
end

local function document_symbols(view, references)
  local file = workspace.index.files[view.doc.abs_filename or view.doc]
  if not file then
    core.log("Ctags has no index for this document yet")
  elseif references then
    navigation:pick("Document references", file.references)
  else
    navigation:pick("Document symbols", file.tags)
  end
end

local function select_language(view)
  core.add_thread(function()
    local languages, err = Client.languages(workspace.options)
    if not languages then core.error("Ctags: %s", err) return end
    if core.active_view ~= view then return end
    local automatic = "Automatic detection"
    table.insert(languages, 1, automatic)
    core.command_view:enter("Ctags parser for this document", {
      typeahead = false,
      suggest = function(text)
        return text == "" and languages or common.fuzzy_match(languages, text)
      end,
      validate = function(_, item) return item ~= nil end,
      submit = function(_, item)
        local language = item.text ~= automatic and item.text:match("^%S+") or nil
        view.doc.ctags_language = language
        core.log("Ctags parser · %s", language or automatic)
      end
    })
  end)
end

command.add(editor, {
  ["ctags:download-language-tags"] = function(view) libraries:request(view, "standard") end,
  ["ctags:update-language-tags"] = function(view) libraries:request(view, "update") end,
  ["ctags:add-library"] = function(view) libraries:request(view, "choose") end,
  ["ctags:remove-library"] = function(view) libraries:remove(view) end,
  ["ctags:select-language"] = select_language,
  ["ctags:goto-definition"] = function(view) navigation:definition(view.doc) end,
  ["ctags:goto-implementation"] = function(view) navigation:definition(view.doc, "implementation") end,
  ["ctags:goto-type-definition"] = function(view) navigation:definition(view.doc, "type") end,
  ["ctags:goto-definition-under-cursor"] = function(view)
    local mouse = core.root_view.mouse
    local line, col = view:resolve_screen_position(mouse.x, mouse.y)
    navigation:definition(view.doc, nil, line, col)
  end,
  ["ctags:show-signature"] = function(view) hints:signature(view) end,
  ["ctags:show-symbol-info"] = function(view) hints:info(view) end,
  ["ctags:view-document-symbols"] = function(view) document_symbols(view) end,
  ["ctags:view-document-references"] = function(view) document_symbols(view, true) end,
  ["ctags:find-tagged-references"] = function(view) navigation:references(view.doc, "tagged") end,
  ["ctags:focus-symbols-tree"] = function() outline:toggle(true) end
})

command.add(function() return #navigation.history > 0 end, {
  ["ctags:go-back"] = function() navigation:back() end
})
if hints.autocomplete then
  command.add(editor, {
    ["ctags:complete"] = function(view) hints:complete(view, true) end
  })
end
if config.plugins.projectsearch ~= false then
  command.add(editor, {
    ["ctags:find-references"] = function(view) navigation:references(view.doc) end,
    ["ctags:preview-rename"] = function(view) navigation:references(view.doc, "rename") end
  })
end

command.add(nil, {
  ["ctags:find-workspace-symbol"] = function() navigation:pick("Workspace symbols") end,
  ["ctags:toggle-symbols-tree"] = function() outline:toggle() end,
  ["ctags:rebuild-index"] = function()
    workspace:rebuild(true)
    core.log("Rebuilding the Ctags index")
  end,
  ["ctags:status"] = function()
    if workspace.error then core.log("Ctags: %s", workspace.error) return end
    local active, view = editor()
    local db = active and libraries:get(view.doc)
    local info = db and string.format(" · %d %s library symbols", db.index.count, db.language) or ""
    core.log("Ctags %s · %d symbols · %d cached files · %d retries · %d skipped%s",
      workspace.scan and "indexing" or "ready", workspace.index.count, workspace.cached,
      workspace.recovered, workspace.skipped, info)
  end
})

keymap.add {
  ["alt+d"] = "ctags:goto-definition",
  ["alt+shift+d"] = "ctags:goto-implementation",
  ["alt+shift+1lclick"] = "ctags:goto-definition-under-cursor",
  ["alt+backspace"] = "ctags:go-back",
  ["alt+a"] = "ctags:show-symbol-info",
  ["ctrl+shift+space"] = "ctags:show-signature",
  ["alt+s"] = "ctags:view-document-symbols",
  ["alt+shift+s"] = "ctags:find-workspace-symbol",
  ["alt+shift+\\"] = "ctags:toggle-symbols-tree",
  ["ctrl+alt+shift+\\"] = "ctags:focus-symbols-tree"
}
if hints.autocomplete then keymap.add { ["ctrl+space"] = "ctags:complete" } end
if config.plugins.projectsearch ~= false then
  keymap.add { ["alt+f"] = "ctags:find-references", ["alt+r"] = "ctags:preview-rename" }
end

local menu = {}
local function item(name, label)
  local id = "ctags:" .. name
  if command.map[id] then
    menu[#menu + 1] = { id = name, text = label, command = id }
  end
end
item("goto-definition", "Go to Definition")
item("goto-implementation", "Go to Implementation or Derived Type")
item("goto-type-definition", "Go to Type Definition")
item("go-back", "Go Back")
menu[#menu + 1] = core.menu_view.DIVIDER
item("complete", "Complete")
item("show-signature", "Signature Help")
item("show-symbol-info", "Symbol Information")
item("view-document-symbols", "Document Symbols...")
item("find-workspace-symbol", "Find Workspace Symbol...")
item("toggle-symbols-tree", "Symbols Tree")
menu[#menu].checked = function() return outline:is_visible() end
item("focus-symbols-tree", "Focus Symbols Tree")
item("select-language", "Select Language for Document...")
item("download-language-tags", "Download Language Tags")
item("update-language-tags", "Update Language Tags")
item("add-library", "Add Library...")
item("remove-library", "Remove Library...")
menu[#menu + 1] = core.menu_view.DIVIDER
item("view-document-references", "Document Reference Tags...")
item("find-tagged-references", "Find Tagged References...")
item("find-references", "Find References by Text")
item("preview-rename", "Preview Rename by Text...")
menu[#menu + 1] = core.menu_view.DIVIDER
item("status", "Index Status")
item("rebuild-index", "Rebuild Index")
core.menu_view:register({ "tools" }, {
  { id = "ctags", text = "Universal Ctags", items = menu }
}, "ctags")

if config.plugins.contextmenu ~= false then
  local contextmenu = require "plugins.contextmenu"
  contextmenu:register(editor, {
    contextmenu.DIVIDER,
    { text = "Go to Definition", command = "ctags:goto-definition" },
    { text = "Show Symbol Info", command = "ctags:show-symbol-info" },
    { text = "Document Symbols", command = "ctags:view-document-symbols" }
  })
end

core.status_view:add_item {
  name = "ctags:library", alignment = StatusView.Item.RIGHT,
  predicate = function()
    local active, view = editor()
    if not active or view.doc.lsp_open then return false end
    local db = libraries:get(view.doc)
    return db and (libraries.busy[db.language] ~= nil
      or (workspace.options.offer_libraries and not next(db.installed)))
  end,
  get_item = function()
    local active, view = editor()
    local language = active and libraries:language(view.doc)
    if not language then return {} end
    if libraries.busy[language] then return { style.dim, "Fetching " .. language .. " tags…" } end
    return { style.accent, "Get " .. language .. " tags" }
  end,
  command = "ctags:download-language-tags",
  tooltip = "Download standard library tags or choose a library for this language"
}

core.status_view:add_item {
  name = "ctags:index", alignment = StatusView.Item.RIGHT,
  predicate = function() return workspace.scan ~= nil or workspace.error ~= nil end,
  get_item = function()
    if workspace.error then return { style.error, "Ctags error" } end
    return { style.dim, "Ctags · " .. workspace.index.count .. " symbols" }
  end,
  command = "ctags:status", tooltip = "Show Ctags index status"
}

return { workspace = workspace, navigation = navigation, hints = hints, outline = outline }
