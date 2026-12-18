local core = require "core"
local common = require "core.common"
local command = require "core.command"
local config = require "core.config"
local test = require "core.test"
local http = require "core.http"
local ctags = require "plugins.ctags"
local workspace = ctags.workspace

local function await(condition)
  local start = system.get_time()
  repeat
    if workspace.error then error(workspace.error) end
    if condition() then return end
    if system.get_time() - start > 5 then error("Timed out waiting for index or UI") end
    coroutine.yield(0.02)
  until false
end

local function write(path, data)
  local f = assert(io.open(path, "wb"))
  f:write(data)
  f:close()
end

local function read(path)
  local f = assert(io.open(path, "rb"))
  local data = f:read("*a")
  f:close()
  return data
end

local function close(view)
  local root = core.root_view.root_node
  local node = root:get_node_for_view(view)
  if node then node:remove_view(root, view) end
  -- The dummy display can run at 0 FPS, skipping core.step's post-draw cleanup.
  if #core.get_views_referencing_doc(view.doc) == 0 then
    for i, doc in ipairs(core.docs) do
      if doc == view.doc then
        table.remove(core.docs, i)
        doc:on_close()
        break
      end
    end
  end
end

local function run(name)
  test.ok(command.perform("ctags:" .. name), name)
end

test.describe("Pragtical integration", function()
  test.before_each(function(ctx)
    ctx.cwd = system.getcwd()
    ctx.root = core.temp_filename("-ctags tests")
    assert(system.mkdir(ctx.root))
    ctx.path = ctx.root .. PATHSEP .. "program.lua"
    ctx.other = ctx.root .. PATHSEP .. "library file.lua"
    local ignored = ctx.root .. PATHSEP .. ".git"
    assert(system.mkdir(ignored))
    write(ignored .. PATHSEP .. "ignore.lua", "function " .. "hiddenTag() end\n")
    write(ctx.path, "local result = Tools:calculateArea(3, 4)\n")
    write(ctx.other, "-- library\nfunction " .. "Tools:calculateArea(w,h)\n  return w * h\nend\n")
    ctx.delay = workspace.options.update_delay
    ctx.hide_info = config.plugins.autocomplete.hide_info
    ctx.max_suggestions = config.plugins.autocomplete.max_suggestions
    ctx.project_tags = workspace.options.project_tags
    workspace.options.project_tags = true
    ctx.previous_root, ctx.http_get = workspace.libraries.root, http.get
    ctx.local_libraries = workspace.options.libraries
    workspace.options.libraries = {}
    workspace.libraries.root = ctx.root .. PATHSEP .. "cache"
    workspace.options.update_delay = 0
    ctx.project = core.add_project(ctx.root)
    ctx.doc = core.open_doc(ctx.path)
    ctx.view = core.root_view:open_doc(ctx.doc)
    ctx.doc:set_selection(1, 23)
    workspace:rebuild()
    await(function() return not workspace.scan and workspace.index.names.calculateArea end)
  end)

  test.after_each(function(ctx)
    workspace.libraries.root, http.get = ctx.previous_root, ctx.http_get
    workspace.options.libraries = ctx.local_libraries
    if core.command_view:is_open() then core.command_view:exit() end
    if ctags.outline:is_visible() then ctags.outline:toggle() end
    ctags.hints:hide_floating()
    ctags.hints.autocomplete.close()
    ctags.hints.autocomplete.map.ctags = nil
    ctags.hints.autocomplete.map.ctags_test_words = nil
    ctags.navigation.history = {}
    workspace.options.update_delay = ctx.delay
    config.plugins.autocomplete.hide_info = ctx.hide_info
    config.plugins.autocomplete.max_suggestions = ctx.max_suggestions
    workspace.options.project_tags = ctx.project_tags
    for i = #core.docs, 1, -1 do
      local doc = core.docs[i]
      if doc.abs_filename and common.path_belongs_to(doc.abs_filename, ctx.root) then
        for _, view in ipairs(core.get_views_referencing_doc(doc)) do close(view) end
      end
    end
    if ctx.project then core.remove_project(ctx.project) end
    system.chdir(ctx.cwd)
    common.rm(ctx.root, true)
    workspace:rebuild()
  end)

  test.test("applies the default-visible Symbols Panel setting without stealing focus", function(ctx)
    local option
    for _, spec in ipairs(workspace.options.config_spec) do
      if spec.path == "show_symbols" then option = spec end
    end
    test.ok(option.default)
    option.on_apply(true)
    test.ok(ctags.outline:is_visible())
    ctags.outline.size.x = 0
    ctags.outline:update()
    test.ok(ctags.outline:get_width() > 0)
    option.on_apply(true)
    test.ok(ctags.outline:is_visible())
    option.on_apply(false)
    test.not_ok(ctags.outline:is_visible())
    test.ok(core.active_view == ctx.view)
  end)

  test.test("preserves the last good tag file when publication fails", function(ctx)
    local storage = require "plugins.ctags.storage"
    local path = ctx.root .. PATHSEP .. "previous.tags"
    local missing = core.temp_filename(".part", ctx.root)
    write(path, "last good version")
    test.not_ok(storage.replace(missing, path))
    test.equal(read(path), "last good version")
    test.is_nil(system.get_file_info(missing .. ".bak"))
  end)

  test.test("reuses disk tags and invalidates edited, deleted and corrupt files", function(ctx)
    local directory = ctx.root .. PATHSEP .. ".pragtical" .. PATHSEP .. "ctags" .. PATHSEP
    local lua = directory .. "Lua.tags"
    test.contains(read(lua), '../../library file.lua\t2;"')
    local css = ctx.root .. PATHSEP .. "site.css"
    write(css, ".libraryPanel { color: red; }\n")
    workspace:rebuild()
    await(function() return not workspace.scan end)
    test.ok(workspace.cached >= 2)
    test.contains(read(directory .. "CSS.tags"), "libraryPanel")
    test.is_nil(read(lua):find("libraryPanel", 1, true))
    local tag = workspace.index:definitions("calculateArea", ctx.path, "Tools")[1]
    test.equal(tag.scope, "Tools")
    test.equal(tag.signature, "(w,h)")
    test.equal(tag.path, ctx.other)
    write(ctx.other, "function differentName() end\n")
    os.remove(css)
    workspace:rebuild()
    await(function() return not workspace.scan end)
    test.ok(workspace.index.names.differentName)
    test.is_nil(workspace.index.names.calculateArea)
    test.is_nil(read(directory .. "CSS.tags"):find("libraryPanel", 1, true))
    write(lua, "truncated")
    workspace:rebuild()
    await(function() return not workspace.scan end)
    test.contains(read(lua), "differentName")
    workspace.options.project_tags = false
    local before = read(lua)
    write(ctx.other, "function offlineName() end\n")
    workspace:rebuild()
    await(function() return not workspace.scan end)
    test.ok(workspace.index.names.offlineName)
    test.equal(read(lua), before)
    test.equal(workspace.cached, 0)
  end)

  test.test("keeps unsaved symbols out of the project files across rebuilds and persists saves", function(ctx)
    local path = ctx.root .. PATHSEP .. ".pragtical" .. PATHSEP .. "ctags" .. PATHSEP .. "Lua.tags"
    ctx.doc:insert(1, 1, "function cacheBufferOnly() end\n")
    workspace:rebuild(true)
    await(function() return not workspace.scan and workspace.index.names.cacheBufferOnly end)
    test.is_nil(read(path):find("cacheBufferOnly", 1, true))
    ctx.doc:save()
    await(function() return read(path):find("cacheBufferOnly", 1, true) end)
  end)

  test.test("opens a definition from a second root and returns to the original caret", function(ctx)
    test.is_nil(workspace.index.names.hiddenTag)
    run("goto-definition")
    test.equal(core.active_view.doc.abs_filename, ctx.other)
    local line, col = core.active_view.doc:get_selection()
    test.equal(line, 2)
    test.equal(col, 16)
    run("go-back")
    test.equal(core.active_view.doc.abs_filename, ctx.path)
    line, col = ctx.doc:get_selection()
    test.equal(line, 1)
    test.equal(col, 23)
  end)

  test.test("refreshes unsaved, undone and saved symbols, and restores disk state on close", function(ctx)
    local doc = ctx.doc
    doc:insert(1, 1, "function " .. "freshTag() end\n")
    await(function() return workspace.index.names.freshTag end)
    doc:undo()
    await(function() return not workspace.index.names.freshTag end)
    doc:insert(1, 1, "function " .. "savedTag() end\n")
    doc:save()
    await(function() return workspace.index.names.savedTag end)
    doc:insert(1, 1, "function " .. "discardedTag() end\n")
    await(function() return workspace.index.names.discardedTag end)
    close(ctx.view)
    await(function()
      return not workspace.open[ctx.path] and not workspace.index.names.discardedTag
        and workspace.index.names.savedTag
    end)
    test.is_nil(system.get_file_info(ctx.root .. PATHSEP .. "tags"))
  end)

  test.test("displays information and argument hints without stealing focus", function(ctx)
    run("show-symbol-info")
    test.ok(ctags.hints.floating_visible)
    test.equal(ctags.hints.rows[1].text, "Tools.calculateArea(w,h)")
    ctx.doc:set_selection(1, 39)
    run("show-signature")
    test.contains(ctags.hints.rows[1].text, "argument 2")
    test.equal(ctags.hints.rows[1].parameter, "h")
    test.ok(core.active_view == ctx.view)
    ctx.doc:set_selection(1, 1)
    ctags.hints:update()
    test.not_ok(ctags.hints.floating_visible)
  end)

  test.test("emphasizes the active parameter and puts matching overloads first", function(ctx)
    local path = ctx.root .. PATHSEP .. "overload.cpp"
    write(path, [[void paint(int x);
void paint(int x, int y);
void render() {
    paint(1, 2);
}
]])
    local doc = core.open_doc(path)
    core.root_view:open_doc(doc)
    await(function() return workspace.index.files[path] and workspace.index.files[path].buffer end)
    doc:set_selection(4, 14)
    run("show-signature")
    local rows = ctags.hints.rows
    test.equal(rows[1].parameter, "int y")
    test.contains(rows[1].text, "argument 2")
    test.ok(rows[1].offset > 0)
    test.equal(#rows, 2)
  end)

  test.test("completes a qualified member through the native popup and shows its signature", function(ctx)
    ctx.doc:set_selection(1, 1)
    core.root_view:on_text_input("Tools.")
    test.ok(ctags.hints.autocomplete.is_open())
    test.ok(command.perform("autocomplete:complete"))
    test.match(ctx.doc.lines[1], "^Tools%.calculateArea")
    core.root_view:on_text_input("(")
    test.equal(ctags.hints.mode, "signature")
    test.ok(ctags.hints.floating_visible)
  end)

  test.test("offers an implicit scope next to a built-in and completes its members", function(ctx)
    write(ctx.other, "function utf8.custom() end\nutf8extra = {}\nfunction utf8extra.byte(text) end\n")
    workspace:rebuild()
    await(function() return not workspace.scan and workspace.index.members.utf8extra end)
    local ac = ctags.hints.autocomplete
    ctx.doc:insert(1, 1, "\n")
    ctx.doc:set_selection(1, 1)
    core.root_view:on_text_input("utf8")
    local items = {}
    for _, item in ipairs(ac.map.ctags.items) do items[item.text] = item end
    test.equal(items.utf8.info, "Module")
    test.ok(items.utf8extra)
    test.equal(items.utf8extra.info, "Scope")
    test.contains(items.utf8extra.desc, "library file.lua")
    core.root_view:on_text_input("e")
    test.ok(command.perform("autocomplete:complete"))
    test.equal(ctx.doc.lines[1], "utf8extra\n")
    core.root_view:on_text_input(".")
    test.equal(ac.map_manually.ctags.items[1].text, "byte")
    test.ok(command.perform("autocomplete:complete"))
    test.equal(ctx.doc.lines[1], "utf8extra.byte\n")
  end)

  test.test("distinguishes Ctags completions from text even with Hide Info enabled", function(ctx)
    local ac = ctags.hints.autocomplete
    local normal = ac.icons.normal
    ctx.doc:set_selection(1, 1)
    config.plugins.autocomplete.hide_info = true
    core.root_view:on_text_input("calculateAr")
    local item = ac.map.ctags.items[1]
    test.equal(item.text, "calculateArea")
    test.equal(item.info, "Function")
    test.contains(ac.icons[item.icon].char, "Function")
    test.ok(ac.icons[item.icon].char ~= normal.char)
    test.ok(config.plugins.autocomplete.hide_info)
    ac.close()
    config.plugins.autocomplete.hide_info = false
    run("complete")
    local manual = ac.map_manually.ctags.items[1]
    test.equal(manual.info, item.info)
    test.equal(utf8.len(ac.icons[manual.icon].char), 1)
    test.ok(ac.icons.normal == normal)
    test.ok(command.perform("autocomplete:complete"))
    test.match(ctx.doc.lines[1], "^calculateArealocal result")
  end)

  test.test("orders tagged completions before shorter words and keeps word fallbacks", function(ctx)
    local ac = ctags.hints.autocomplete
    ac.add { name = "ctags_test_words", items = { calcul = "normal", calculateArea = "normal" } }
    ctx.doc:insert(1, 1, "\n\n")
    ctx.doc:set_selection(1, 1)
    config.plugins.autocomplete.max_suggestions = 1
    core.root_view:on_text_input("calcu")
    test.ok(command.perform("autocomplete:complete"))
    test.equal(ctx.doc.lines[1], "calculateArea\n")
    config.plugins.autocomplete.max_suggestions = 2
    ctx.doc:set_selection(2, 1)
    core.root_view:on_text_input("calcu")
    test.ok(command.perform("autocomplete:next"))
    test.ok(command.perform("autocomplete:complete"))
    test.equal(ctx.doc.lines[2], "calcul\n")
    test.equal(common.fuzzy_match({ "calculateArea", "calcul" }, "calcu", false)[1], "calcul")
  end)

  test.test("retains an exact automatic match with metadata and accepts it without editing", function(ctx)
    local ac = ctags.hints.autocomplete
    ac.add { name = "ctags_test_words", items = { calculateArea = "normal", calculateAreas = "normal" } }
    ctx.doc:insert(1, 1, "\n")
    ctx.doc:set_selection(1, 1)
    core.root_view:on_text_input("calculateAre")
    core.root_view:on_text_input("a")
    local item = ac.map.ctags.items[1]
    test.equal(item.text, "calculateArea")
    test.equal(item.info, "Function")
    test.contains(item.desc, "library file.lua")
    local before = ctx.doc:get_change_id()
    test.ok(command.perform("autocomplete:complete"))
    test.equal(ctx.doc:get_change_id(), before)
    test.not_ok(ac.is_open())
    run("complete")
    test.equal(ac.map_manually.ctags.items[1].info, "Function")
    test.ok(command.perform("autocomplete:complete"))
    test.equal(ctx.doc:get_change_id(), before)
  end)

  test.test("keeps a bare literal distinct from a same-named field as typing continues", function(ctx)
    local path = ctx.root .. PATHSEP .. "example.php"
    write(ctx.root .. PATHSEP .. "other.php", "<?php class Other { public $self; }\n")
    write(path, "<?php\nclass Example { function demo() {\n    \n} }\n")
    local doc = core.open_doc(path)
    core.root_view:open_doc(doc)
    workspace:rebuild()
    await(function() return not workspace.scan and workspace.index.names.self end)
    local ac = ctags.hints.autocomplete
    doc:set_selection(3, 5)
    for _, text in ipairs { "sel", "f" } do
      core.root_view:on_text_input(text)
      local found
      for _, item in ipairs(ac.map.ctags.items) do
        if item.text == "self" then found = item end
      end
      test.ok(found)
      test.equal(found.info, "Literal")
      test.contains(found.desc, "Built-ins")
    end
  end)

  test.test("an exact library name remains selectable alongside a longer local", function(ctx)
    ctx.doc:insert(1, 1, "local function demo(printer)\n  \nend\n")
    ctx.doc:set_selection(2, 3)
    await(function()
      local file = workspace.index.files[ctx.path]
      return file and file.buffer and file.tags[1] and file.tags[1].name == "demo"
    end)
    core.root_view:on_text_input("print")
    local names = {}
    for _, item in ipairs(ctags.hints.autocomplete.map_manually.ctags.items) do
      names[item.text] = item.info
    end
    test.equal(names.printer, "Parameter")
    test.equal(names.print, "Function")
    test.ok(command.perform("autocomplete:complete"))
    test.equal(ctx.doc.lines[2], "  print\n")
  end)

  test.test("assigns icons to every installed parser kind and preserves custom kind labels", function()
    local icons = require "plugins.ctags.icons"
    local ac = ctags.hints.autocomplete
    local items = { customBlock = { tag = { kind = "customBlock" } } }
    for _, kinds in pairs(workspace.kinds) do
      for _, kind in pairs(kinds) do items[kind] = { tag = { kind = kind } } end
    end
    config.plugins.autocomplete.hide_info = false
    icons.decorate(ac, items)
    for kind, item in pairs(items) do
      local icon = ac.icons[item.icon]
      test.ok(item.info and item.info ~= "", kind)
      test.ok(icon and icon.char ~= ac.icons.normal.char, kind)
      test.equal(icons.tree(item.tag), icon.char)
    end
    test.equal(items.customBlock.info, "Custom Block")
    test.equal(items.method.info, "Method")
    test.ok(ac.icons[items.method.icon].char ~= ac.icons[items["function"].icon].char)
    test.ok(ac.icons[items.class.icon].char ~= ac.icons[items.variable.icon].char)
    test.ok(ac.icons[items["local"].icon].char ~= ac.icons[items.parameter.icon].char)
  end)

  test.test("shows scope icons for inferred groups and the reported kind for their immediate parent", function(ctx)
    local icons = require "plugins.ctags.icons"
    local panel = ctags.outline
    local items = panel.items {
      { name = "show", kind = "method", scope = "ui::Viewer", scope_kind = "class",
        path = ctx.path, line = 1 }
    }
    local group, class = items[1], items[1].childs[1]
    local folder = icons.tree({ kind = "scope" })
    local class_icon = icons.tree({ kind = "class" })
    test.equal(panel.tree:get_item_icon(group), folder)
    test.equal(panel.tree:get_item_icon(class), class_icon)
    test.is_nil(panel.tree:get_item_icon({ name = "", label = "No symbols" }))
    test.is_nil(class.data)
  end)

  test.test("uses the active parser's kind letters for imported tags", function(ctx)
    local path = ctx.root .. PATHSEP .. "api.tags"
    write(path, 'importedName\t/unknown\t1;"\tf\n')
    for language, expected in pairs { Lua = "Function", ["C#"] = "Field" } do
      workspace.options.libraries[language] = { path }
      ctx.doc.ctags_language = language
      workspace:rebuild()
      await(function()
        local db = workspace.libraries:get(ctx.doc)
        return db and db.index.names.importedName
      end)
      local items = workspace.libraries:get(ctx.doc).index:complete("imported")
      require("plugins.ctags.icons").decorate(ctags.hints.autocomplete, items)
      test.equal(items.importedName.info, expected)
    end
  end)

  test.test("manual completion leaves an existing identifier intact", function(ctx)
    local original = ctx.doc.lines[1]
    ctx.doc:set_selection(1, 27)
    run("complete")
    test.ok(command.perform("autocomplete:complete"))
    test.equal(ctx.doc.lines[1], original)
    local _, col = ctx.doc:get_selection()
    test.equal(col, 35)
  end)

  test.test("completes Lua file locals and jumps to the declaration without a function tag", function(ctx)
    local doc, ac = ctx.doc, ctags.hints.autocomplete
    await(function() return workspace.index.files[ctx.path] and workspace.index.files[ctx.path].buffer end)
    local previous = workspace.index.files[ctx.path]
    doc:insert(1, 1, "local threads_pending = false\n\n")
    doc:set_selection(2, 1)
    core.root_view:on_text_input("threads_")
    local source = ac.map_manually.ctags
    test.ok(source)
    local item = source.items[1]
    test.equal(item.text, "threads_pending")
    test.equal(item.info, "Local")
    test.contains(item.desc, "local threads_pending = false")
    test.ok(command.perform("autocomplete:complete"))
    test.equal(doc.lines[2], "threads_pending\n")
    run("show-symbol-info")
    test.contains(ctags.hints.rows[2].text, "local threads_pending = false")
    run("goto-definition")
    local line, col = doc:get_selection()
    test.equal(line, 1)
    test.equal(col, 7)
    await(function() return workspace.index.files[ctx.path] ~= previous end)
    test.is_nil(workspace.index.names.threads_pending)
  end)

  test.test("keeps file locals visible in functions and restores shadowed names after blocks", function(ctx)
    local scopes = require "plugins.ctags.locals"
    local doc = ctx.doc
    doc:insert(1, 1, [[local first, second = 1, 2
local quoted = "local fake = 2"
-- local ignored = 3
local function shadowExample(first)
  local inner = first
  if first then
    local second = 4
    print(second)
  end
  print(second)
end
print(first)
local later = 5
]])
    await(function()
      local file = workspace.index.files[ctx.path]
      return file and file.tags[1] and file.tags[1].name == "shadowExample"
    end)
    local file = workspace.index.files[ctx.path]
    local inside = scopes.visible(file, doc, 8, 5)
    test.equal(inside.first.kind, "parameter")
    test.equal(inside.second.line, 7)
    test.equal(inside.inner.line, 5)
    test.equal(scopes.visible(file, doc, 10, 3).second.line, 1)
    local outside = scopes.visible(file, doc, 12, 1)
    test.equal(outside.first.line, 1)
    test.equal(outside.second.line, 1)
    test.is_nil(outside.inner)
    test.is_nil(outside.ignored)
    test.is_nil(outside.fake)
    test.is_nil(outside.later)
    doc:insert(1, 1, "-- ")
    test.is_nil(scopes.visible(file, doc, 12, 1).first)
  end)

  test.test("tracks lexical blocks without replacing explicit JavaScript tags", function(ctx)
    local path = ctx.root .. PATHSEP .. "blocks.js"
    write(path, [[const apiName = 42;
function own(input) {
  let value = input;
  {
    let value = 1;
    use(value);
  }
  return value;
}
use(apiName);
]])
    local doc = core.open_doc(path)
    core.root_view:open_doc(doc)
    await(function() return workspace.index.files[path] and workspace.index.files[path].buffer end)
    local file = workspace.index.files[path]
    local scopes = require "plugins.ctags.locals"
    test.equal(scopes.visible(file, doc, 6, 5).value.line, 5)
    test.equal(scopes.visible(file, doc, 8, 3).value.line, 3)
    local outside = scopes.visible(file, doc, 10, 1)
    test.is_nil(outside.value)
    test.is_nil(outside.input)
    test.is_nil(outside.apiName)
    test.equal(workspace.index:complete("apiN", path).apiName.tag.kind, "constant")
  end)

  test.test("restores enclosing parameters after a nested function closes", function(ctx)
    local scopes = require "plugins.ctags.locals"
    for ext, body in pairs {
      lua = [[local function outer(outerArg)
  local captured = outerArg
  local function inner(innerArg)
    return captured
  end
  return outerArg
end
]],
      py = [[def outer(outerArg):
    captured = outerArg
    def inner(innerArg):
        return captured

    return outerArg
]]
    } do
      local path = ctx.root .. PATHSEP .. "nested." .. ext
      write(path, body)
      local doc = core.open_doc(path)
      core.root_view:open_doc(doc)
      await(function() return workspace.index.files[path] and workspace.index.files[path].buffer end)
      local file = workspace.index.files[path]
      local nested = scopes.visible(file, doc, 4, 5)
      test.ok(nested.outerArg and nested.innerArg and nested.captured, ext)
      local outer = scopes.visible(file, doc, 6, 5)
      test.ok(outer.outerArg and outer.captured, ext)
      test.is_nil(outer.innerArg, ext)
    end
  end)

  test.test("keeps C++ blocks and inherited members in their original namespace", function(ctx)
    local path = ctx.root .. PATHSEP .. "render.cpp"
    write(path, [[namespace client {
struct Base { void display(); };
struct Panel : Base { void view(); };
}
namespace server {
struct Base { void listen(); };
struct Panel : Base { void save(); };
}
void render(client::Panel arg) {
  int n = 0;
  {
    int inner = n;
    client::Panel *panel = &arg;
    panel->display();
  }
  n++;
}
]])
    local doc = core.open_doc(path)
    core.root_view:open_doc(doc)
    await(function() return workspace.index.files[path] and workspace.index.files[path].buffer end)
    local scopes, file = require "plugins.ctags.locals", workspace.index.files[path]
    local inside = scopes.visible(file, doc, 14, 12)
    test.ok(inside.inner and inside.panel and inside.n and inside.arg)
    local outside = scopes.visible(file, doc, 16, 3)
    test.ok(outside.n and outside.arg)
    test.is_nil(outside.inner)
    test.is_nil(outside.panel)
    doc:set_selection(14, 12)
    run("complete")
    local names = {}
    for _, item in ipairs(ctags.hints.autocomplete.map_manually.ctags.items) do names[item.text] = true end
    test.ok(names.display and names.view)
    test.is_nil(names.save)
    test.is_nil(names.listen)
    ctags.hints.autocomplete.close()
    doc:set_selection(14, 16)
    run("goto-definition")
    test.equal(doc:get_selection(), 2)
    run("go-back")
    doc:set_selection(14, 7)
    run("goto-type-definition")
    test.equal(doc:get_selection(), 3)
  end)

  test.test("uses the imported module for completion, signatures and navigation", function(ctx)
    local dir = ctx.root .. PATHSEP .. "tools"
    assert(system.mkdir(dir))
    local library = dir .. PATHSEP .. "math_utils.lua"
    write(library, "local M = {}\nfunction M.square(value) return value * value end\nreturn M\n")
    write(ctx.other, "function M.square(unrelated) end\nfunction M.squander() end\n")
    local doc = ctx.doc
    doc:insert(1, 1, 'local calc = require "tools.math_utils"\n\n')
    doc:set_selection(2, 1)
    workspace:rebuild()
    await(function() return not workspace.scan and workspace.index.files[library] end)
    core.root_view:on_text_input("calc.")
    local items = ctags.hints.autocomplete.map_manually.ctags.items
    test.equal(#items, 1)
    test.equal(items[1].text, "square")
    test.contains(items[1].desc, "math_utils.lua")
    test.ok(command.perform("autocomplete:complete"))
    core.root_view:on_text_input("(")
    test.contains(ctags.hints.rows[1].text, "square(value)")
    doc:set_selection(2, 7)
    run("goto-definition")
    test.equal(core.active_view.doc.abs_filename, library)
    test.equal(core.active_view.doc:get_selection(), 2)
    run("go-back")
    doc:remove(1, 1, 2, 1)
    doc:insert(1, 1, 'local calc = require "library file"\n')
    doc:set_selection(2, 6)
    run("complete")
    local names = {}
    for _, item in ipairs(ctags.hints.autocomplete.map_manually.ctags.items) do names[item.text] = true end
    test.ok(names.squander)
  end)

  test.test("ignores imports in comments, shadowed bindings and closed blocks", function(ctx)
    local Context = require "plugins.ctags.context"
    local doc = ctx.doc
    doc:insert(1, 1, [=[--[[
local commented = require "library file"
]]
do
  local tools = require "library file"
  do
    local tools = {}
    tools.run()
  end
  tools.run()
end
tools.run()
]=])
    local function at(line) return Context.at(workspace.index, doc, line, 4) end
    test.is_nil(at(8).imports.tools)
    test.ok(at(10).imports.tools.paths[ctx.other])
    local outside = at(12)
    test.is_nil(outside.imports.tools)
    test.is_nil(outside.imports.commented)
    test.is_nil(outside.preferred[ctx.other])
  end)

  test.test("resolves constructor aliases and inherited members across imports", function(ctx)
    local path = ctx.root .. PATHSEP .. "view.py"
    local lib = ctx.root .. PATHSEP .. "widgets.py"
    write(lib, [[class Base:
    def display(self, title): pass
class Viewer(Base):
    pass
]])
    write(ctx.root .. PATHSEP .. "elsewhere.py", [[class Viewer:
    def discard(self): pass
    def display(self, wrong): pass
]])
    write(path, [[from widgets import Viewer as Screen
def render():
    panel = Screen()
    copy = panel
    copy.
]])
    local doc = core.open_doc(path)
    core.root_view:open_doc(doc)
    workspace:rebuild()
    await(function() return not workspace.scan and workspace.index.files[path].locals end)
    doc:set_selection(5, #doc.lines[5])
    run("complete")
    local source = ctags.hints.autocomplete.map_manually.ctags
    test.equal(#source.items, 1)
    test.equal(source.items[1].text, "display")
    test.ok(command.perform("autocomplete:complete"))
    run("show-symbol-info")
    test.contains(ctags.hints.rows[1].text, "display(self, title)")
    core.root_view:on_text_input("(")
    test.equal(ctags.hints.rows[1].parameter, "title")
    doc:set_selection(5, #doc.lines[5] - 1)
    run("goto-definition")
    test.equal(core.active_view.doc.abs_filename, lib)
    test.equal(core.active_view.doc:get_selection(), 2)
    run("go-back")
    doc:set_selection(4, 7)
    run("goto-type-definition")
    test.equal(core.active_view.doc.abs_filename, lib)
    test.equal(core.active_view.doc:get_selection(), 3)
  end)

  test.test("ranks imported names before unrelated shorter completions in the popup", function(ctx)
    local path = ctx.root .. PATHSEP .. "app.js"
    local lib = ctx.root .. PATHSEP .. "geometry.js"
    write(lib, "export function measureLength(value) { return value.length; }\n")
    write(ctx.root .. PATHSEP .. "other.js", "function measure() {}\nfunction measureLength(other) {}\n")
    write(path, "import { measureLength, measureLength as lengthOf } from './geometry.js';\n\n\n")
    local doc = core.open_doc(path)
    core.root_view:open_doc(doc)
    workspace:rebuild()
    await(function() return not workspace.scan and workspace.index.files[lib] end)
    doc:set_selection(2, 1)
    config.plugins.autocomplete.max_suggestions = 1
    core.root_view:on_text_input("measu")
    test.ok(command.perform("autocomplete:complete"))
    test.equal(doc.lines[2], "measureLength\n")
    run("goto-definition")
    test.equal(core.active_view.doc.abs_filename, lib)
    run("go-back")
    doc:set_selection(3, 1)
    core.root_view:on_text_input("lengthO")
    test.ok(command.perform("autocomplete:complete"))
    test.equal(doc.lines[3], "lengthOf\n")
    run("goto-definition")
    test.equal(core.active_view.doc.abs_filename, lib)
  end)

  test.test("follows renamed default exports through constructors and implementations", function(ctx)
    local path, lib = ctx.root .. PATHSEP .. "main.js", ctx.root .. PATHSEP .. "viewer.js"
    write(lib, [[export default class Viewer {
  display(title) {}
}
export class Preview extends Viewer {}
]])
    write(ctx.root .. PATHSEP .. "other.js", "class Viewer { discard() {} }\n")
    write(path, [[import Screen from './viewer';
const panel = new Screen();
panel.display();
]])
    local doc = core.open_doc(path)
    core.root_view:open_doc(doc)
    workspace:rebuild()
    await(function() return not workspace.scan and workspace.index.files[lib] end)
    doc:set_selection(3, 7)
    run("complete")
    local source = ctags.hints.autocomplete.map_manually.ctags
    test.equal(#source.items, 1)
    test.equal(source.items[1].text, "display")
    ctags.hints.autocomplete.close()
    doc:set_selection(2, 21)
    run("goto-definition")
    test.equal(core.active_view.doc.abs_filename, lib)
    test.equal(core.active_view.doc:get_selection(), 1)
    run("go-back")
    run("goto-implementation")
    test.equal(core.active_view.doc.abs_filename, lib)
    test.equal(core.active_view.doc:get_selection(), 4)
  end)

  test.test("follows imported parameter, local and return types in PHP and TypeScript", function(ctx)
    local dir = ctx.root .. PATHSEP .. "Data"
    assert(system.mkdir(dir))
    for ext, body in pairs {
      ts = [[import { Page as Screen } from "./Data/Page";
function create(): Screen { return new Screen(); }
function render(arg: Screen) {
    const widget = new Screen();
    arg.display();
    widget.display();
    create().display();
}
]],
      php = [[<?php
use Data\Page as Screen;
function create(): Screen { return new Screen(); }
function render(Screen $arg) {
    $widget = new Screen();
    $arg->display();
    $widget->display();
    create()->display();
}
]]
    } do
      local path = ctx.root .. PATHSEP .. "render." .. ext
      local lib = dir .. PATHSEP .. "Page." .. ext
      local declaration = ext == "php" and "class Page { public function display() {} }"
        or "export class Page { display() {} }"
      write(path, body)
      write(lib, (ext == "php" and "<?php namespace Data;\n" or "") .. declaration .. "\n")
      write(ctx.root .. PATHSEP .. "Other." .. ext,
        (ext == "php" and "<?php namespace Other;\n" or "") .. declaration .. "\n")
      local doc = core.open_doc(path)
      core.root_view:open_doc(doc)
      workspace:rebuild()
      await(function() return not workspace.scan and workspace.index.files[path].locals end)
      test.is_nil(workspace.index.names.widget)
      for n, line in ipairs(doc.lines) do
        local pos = line:find("display", 1, true)
        if pos then
          doc:set_selection(n, pos)
          run("goto-definition")
          test.equal(core.active_view.doc and core.active_view.doc.abs_filename, lib, ext .. " " .. line)
          run("go-back")
        end
      end
    end
  end)

  test.test("completes PHP parameters and locals only within the declaring function", function(ctx)
    local path = ctx.root .. PATHSEP .. "local.php"
    write(path, [[<?php
function oldTask($unused) {
    $otherValue = 12;
}
function currentTask(string $inputValue) {
    $localValue = 42;
    // closing braces here } are comments
    $loc
    $laterValue = 2;
}
]])
    local doc = core.open_doc(path)
    core.root_view:open_doc(doc)
    await(function() return workspace.index.files[path] and workspace.index.files[path].buffer end)
    local file = workspace.index.files[path]
    local visible = require("plugins.ctags.locals").visible(file, doc, 8, 9)
    test.ok(visible.localValue)
    test.ok(visible.inputValue)
    test.is_nil(visible.otherValue)
    test.is_nil(visible.laterValue)
    test.is_nil(workspace.index.names.localValue)
    doc:set_selection(8, 9)
    run("complete")
    test.ok(command.perform("autocomplete:complete"))
    test.equal(doc.lines[8], "    $localValue\n")
    run("goto-definition")
    local line = doc:get_selection()
    test.equal(line, 6)
  end)

  test.test("offers function-scoped names across parsers and signature formats", function(ctx)
    local scopes = require "plugins.ctags.locals"
    for ext, source in pairs {
      lua = "local function build(inputValue)\n  local insideValue = 1\n  ins\nend\n",
      js = "function build(inputValue) {\n  const insideValue = 1;\n  ins\n}\n",
      py = "def build(inputValue):\n  insideValue = 1\n  ins\n",
      rs = "fn build(inputValue: &str) {\n  let insideValue = 1;\n  ins;\n}\n",
      R = "build <- function(inputValue) {\n  insideValue <- 1\n  ins\n}\n",
      cpp = "void build(int inputValue) {\n  int insideValue = 1;\n  ins;\n}\n"
    } do
      local path = ctx.root .. PATHSEP .. "scope." .. ext
      write(path, source)
      local doc = core.open_doc(path)
      core.root_view:open_doc(doc)
      await(function() return workspace.index.files[path] and workspace.index.files[path].buffer end)
      local file = workspace.index.files[path]
      local visible = scopes.visible(file, doc, 3, 6)
      test.ok(visible and visible.insideValue, ext .. " local")
      test.ok(visible and visible.inputValue, ext .. " parameter")
      test.is_nil(workspace.index.names.insideValue)
      doc:set_selection(3, 6)
      run("complete")
      local item
      for _, candidate in ipairs(ctags.hints.autocomplete.map_manually.ctags.items) do
        if candidate.text == "insideValue" then item = candidate end
      end
      test.ok(item and (item.info == "Local" or item.info == "Function Var"), ext)
      test.ok(ctags.hints.autocomplete.icons[item.icon])
      test.ok(command.perform("autocomplete:complete"))
      test.match(doc.lines[3], "insideValue")
      run("complete")
      test.equal(ctags.hints.autocomplete.map_manually.ctags.items[1].text, "insideValue")
      ctags.hints.autocomplete.close()
    end
  end)

  test.test("bounds unscoped local tags by method ranges and signature names by closing braces", function(ctx)
    local scopes = require "plugins.ctags.locals"
    for ext, source in pairs {
      java = "class Sample {\n void build() {\n int inside = 1;\n return;\n }\n}\n",
      rs = "fn build(inside: usize) {\n // brace in comment }\n let value = 0;\n value;\n}\n\n"
    } do
      local path = ctx.root .. PATHSEP .. "range." .. ext
      write(path, source)
      local doc = core.open_doc(path)
      core.root_view:open_doc(doc)
      await(function() return workspace.index.files[path] and workspace.index.files[path].buffer end)
      local file = workspace.index.files[path]
      local inside = scopes.visible(file, doc, 4, 2)
      test.ok(inside and inside.inside, ext)
      local outside = scopes.visible(file, doc, 6, 1)
      test.not_ok(outside and outside.inside, ext)
      test.is_nil(workspace.index.names.inside)
    end
  end)

  test.test("offers a library once, refreshes its tags and reuses them offline", function(ctx)
    local libraries = workspace.libraries
    local offer = core.status_view:get_item("ctags:library")
    local function ready()
      local db = libraries:get(ctx.doc)
      return db and not libraries.busy.Lua and not db.loading
    end
    await(ready)
    test.ok(offer:predicate())
    test.equal(offer:get_item()[2], "Get Lua tags")
    local symbol = "firstLibraryMethod"
    local requests = {}
    http.get = function(url, _, options)
      requests[#requests + 1] = url
      if url == "https://devdocs.io/docs.json" then
        options.on_chunk('[{"name":"Lua","slug":"lua~5.4","version":"5.4"}]')
      else
        options.on_chunk('{"entries":[{"name":"table.' .. symbol .. '()"}]}')
      end
      options.on_done(true, nil, nil, { status = 200 })
    end
    test.ok(command.perform(offer.command))
    await(ready)
    test.equal(requests[2], "https://documents.devdocs.io/lua~5.4/index.json")
    test.not_ok(offer:predicate())
    test.ok(libraries:get(ctx.doc).index.names.firstLibraryMethod)
    test.is_nil(workspace.index.names.firstLibraryMethod)
    local filename = libraries:directory("Lua") .. PATHSEP .. "standard.tags"
    test.ok(system.get_file_info(filename))
    symbol = "secondLibraryMethod"
    run("update-language-tags")
    await(ready)
    test.is_nil(libraries:get(ctx.doc).index.names.firstLibraryMethod)
    test.ok(libraries:get(ctx.doc).index.names.secondLibraryMethod)
    test.equal(#requests, 4)
    symbol = "invalid name with spaces"
    run("update-language-tags")
    await(ready)
    http.get = function() error("Unexpected network access") end
    workspace:rebuild()
    await(ready)
    test.ok(libraries:get(ctx.doc).index.names.secondLibraryMethod)
    ctx.doc:set_selection(1, 1)
    core.root_view:on_text_input("table.secondLibrary")
    run("complete")
    test.ok(command.perform("autocomplete:complete"))
    test.match(ctx.doc.lines[1], "^table%.secondLibraryMethod")
    run("remove-library")
    core.command_view:submit()
    test.is_nil(system.get_file_info(filename))
    test.ok(offer:predicate())
  end)

  test.test("offers standard headers only inside includes and completes typed library members", function(ctx)
    local lib = ctx.root .. PATHSEP .. "cpp.tags"
    write(lib, 'push_back\t/unknown\t1;"\tkind:method\tclass:std::vector\tsignature:(const T &item)\n')
    workspace.options.libraries["C++"] = { lib }
    local source = ctx.root .. PATHSEP .. "example.cpp"
    write(source, "#include <iostre>\nvoid draw() { std::vector<int> values;\nvalues.push_b\n}\n")
    local doc = core.open_doc(source)
    core.root_view:open_doc(doc)
    workspace:rebuild()
    await(function()
      local db = workspace.libraries:get(doc)
      local file = workspace.index.files[source]
      return db and db.index.names.push_back and file and file.locals
    end)
    test.is_nil(workspace.libraries:get(doc).index.names.iostream)
    doc:set_selection(1, #doc.lines[1] - 1)
    run("complete")
    test.equal(ctags.hints.autocomplete.map_manually.ctags.items[1].info, "Header")
    test.ok(command.perform("autocomplete:complete"))
    test.equal(doc.lines[1], "#include <iostream>\n")
    run("complete")
    test.equal(ctags.hints.autocomplete.map_manually.ctags.items[1].text, "iostream")
    ctags.hints.autocomplete.close()
    doc:set_selection(3, #doc.lines[3])
    run("complete")
    test.ok(command.perform("autocomplete:complete"))
    test.equal(doc.lines[3], "values.push_back\n")
    run("complete")
    test.equal(ctags.hints.autocomplete.map_manually.ctags.items[1].text, "push_back")
    ctags.hints.autocomplete.close()
    core.root_view:on_text_input("(")
    test.ok(ctags.hints.floating_visible)
    test.contains(ctags.hints.rows[1].text, "std::vector::push_back(const T &item)")
  end)

  test.test("pins a version chosen in the picker and converts a large response in a worker", function(ctx)
    local libraries = workspace.libraries
    local downloads = {}
    http.get = function(url, _, options)
      if url == "https://devdocs.io/docs.json" then
        options.on_chunk('[{"name":"Lua","slug":"lua~5.5","version":"5.5"},'
          .. '{"name":"Lua","slug":"lua~5.2","version":"5.2"}]')
      else
        downloads[#downloads + 1] = url
        options.on_chunk('{"entries":[{"name":"package.pinnedExample()"}],')
        options.on_chunk('"padding":"' .. ("a"):rep(270000) .. '"}')
      end
      options.on_done(true, nil, nil, { status = 200 })
    end
    local function ready()
      local db = libraries:get(ctx.doc)
      return db and not libraries.busy.Lua and not db.loading
    end
    await(ready)
    run("add-library")
    core.command_view:update_suggestions("Lua 5.2")
    core.command_view:submit()
    await(ready)
    test.ok(libraries:get(ctx.doc).installed["lua~5.2"])
    test.ok(libraries:get(ctx.doc).index.names.pinnedExample)
    run("update-language-tags")
    await(ready)
    test.equal(#downloads, 2)
    test.equal(downloads[1], "https://documents.devdocs.io/lua~5.2/index.json")
    test.equal(downloads[2], downloads[1])
  end)

  test.test("opens a header using the complete include path recorded by Ctags", function(ctx)
    local dir = ctx.root .. PATHSEP .. "include"
    assert(system.mkdir(dir))
    local header = dir .. PATHSEP .. "math.h"
    local source = ctx.root .. PATHSEP .. "app.c"
    write(header, "/* empty header */\n")
    write(source, '#include "include/math.h"\n')
    local doc = core.open_doc(source)
    core.root_view:open_doc(doc)
    doc:set_selection(1, 20)
    workspace:rebuild()
    await(function() return not workspace.scan end)
    run("goto-definition")
    test.equal(core.active_view.doc.abs_filename, header)
    run("go-back")
    test.equal(core.active_view.doc.abs_filename, source)
  end)

  test.test("replacing a large workspace query cancels its old results", function(ctx)
    local index = workspace.index
    local tags = {}
    for i = 1, 16000 do
      tags[i] = { path = ctx.path, name = "tempName" .. i, kind = "function", line = i }
    end
    index:replace(ctx.path, { tags = tags, references = {}, languages = {} })
    run("find-workspace-symbol")
    local prompt = core.command_view
    prompt:update_suggestions("tempName")
    prompt:update_suggestions("calculateArea")
    await(function() return #prompt.suggestions > 0 end)
    test.equal(#prompt.suggestions, 1)
    test.equal(prompt.suggestions[1].tag.name, "calculateArea")
  end)

  test.test("filters the workspace picker and opens the symbol tree from a result", function(ctx)
    run("find-workspace-symbol")
    local prompt = core.command_view
    prompt:update_suggestions("calculateArea")
    test.equal(prompt.suggestions[1].tag.path, ctx.other)
    prompt:submit()
    run("focus-symbols-tree")
    local panel = ctags.outline
    test.ok(panel:is_visible())
    test.equal(panel.tree.items[1].name, "Tools")
    test.equal(panel.tree.items[1].childs[1].data.name, "calculateArea")
    test.ok(command.perform("ctags-tree:cycle-focus"))
    test.ok(core.active_view == panel.filter.textview)
    test.ok(command.perform("ctags-tree:unfocus"))
    test.equal(core.active_view.doc.abs_filename, ctx.other)
  end)

  test.test("selects an installed parser and can switch back to automatic detection", function(ctx)
    local function choose(name)
      run("select-language")
      local prompt = core.command_view
      await(function() return prompt:is_open() end)
      prompt:update_suggestions(name)
      prompt:submit()
    end
    choose("Python")
    test.equal(ctx.doc.ctags_language, "Python")
    await(function() return workspace.index.files[ctx.path].languages.Python end)
    choose("Automatic detection")
    test.is_nil(ctx.doc.ctags_language)
    await(function() return workspace.index.files[ctx.path].languages.Lua end)
  end)

  test.test("discards the old project on removal and can rebuild while scanning", function(ctx)
    local old = workspace.index
    core.remove_project(ctx.project)
    await(function() return old ~= workspace.index and not workspace.scan end)
    test.is_nil(workspace.index.names.calculateArea)
    ctx.project = core.add_project(ctx.root)
    run("rebuild-index")
    run("rebuild-index")
    await(function() return not workspace.scan and workspace.index.names.calculateArea end)
    test.equal(#workspace.index:lookup("calculateArea", ctx.path), 1)
  end)
end)
