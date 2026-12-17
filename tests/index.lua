local test = require "core.test"
local Doc = require "core.doc"
local Index = require "plugins.ctags.index"
local Context = require "plugins.ctags.context"
local Outline = require "plugins.ctags.outline"

local function put(index, path, language, tags)
  for i, tag in ipairs(tags) do
    tag.line = tag.line or i
    tag.kind = tag.kind or "function"
    tag.language, tag.path = language, path
  end
  index:replace(path, { path = path, tags = tags, references = {}, languages = { [language] = true } })
end

test.describe("Symbol index", function()
  test.test("ranks overloads by qualifier and language, and updates all lookup tables on edits", function()
    local index = Index.new()
    put(index, "a.py", "Python", { { name = "build", scope = "A" }, { name = "big" } })
    put(index, "b.py", "Python", { { name = "build", scope = "B" }, { name = "B", inherits = "A" } })
    put(index, "main.lua", "Lua", { { name = "build" }, { name = "builder" } })
    local tags = index:lookup("build", "a.py", "B")
    test.equal(#tags, 3)
    test.equal(tags[1].path, "b.py")
    test.equal(tags[2].path, "a.py")
    test.equal(tags[3].path, "main.lua")
    local items = index:complete("bu", "a.py")
    test.ok(items.build)
    test.is_nil(items.builder)
    test.ok(index.derived.A)
    index:replace("b.py", nil)
    test.equal(index.count, 4)
    test.is_nil(index.derived.A)
    test.is_nil(index.members.B)
    put(index, "a.py", "Python", {})
    test.is_nil(index.names.big)
    test.is_nil(index.prefixes.bi)
    test.equal(#index:lookup("build", "main.lua"), 1)
  end)

  test.test("resolves typed receivers and restricts member completion", function()
    local index = Index.new()
    put(index, "a.cpp", "C++", {
      { name = "Viewer", kind = "class" },
      { name = "panel", kind = "variable", typeref = "ui::Viewer *" },
      { name = "show", scope = "ui::Viewer" }, { name = "shadow" }
    })
    local doc = Doc()
    doc.abs_filename = "a.cpp"
    doc:insert(1, 1, "panel->show()")
    local name, _, _, receiver = Context.symbol(index, doc, 1, 10)
    test.equal(name, "show")
    test.equal(receiver, "Viewer")
    local items = index:complete("sh", doc.abs_filename, receiver)
    test.ok(items.show)
    test.is_nil(items.shadow)
  end)

  test.test("completes scopes without inventing definitions and prefers explicit tags", function()
    local index = Index.new()
    put(index, "main.cpp", "C++", { { name = "panel", kind = "variable", typeref = "ui::Viewer" } })
    put(index, "viewer.cpp", "C++", {
      { name = "show", scope = "ui::Viewer", scope_kind = "class" }
    })
    put(index, "other.py", "Python", { { name = "Viewer", kind = "class" } })
    local item = index:complete("vie", "main.cpp").Viewer
    test.ok(item)
    test.equal(item.tag.kind, "class")
    test.contains(item.desc, "viewer.cpp")
    test.is_nil(index:complete("Vie", "main.cpp", "Viewer").Viewer)
    test.equal(#index:lookup("Viewer", "main.cpp"), 1)
    put(index, "viewer.h", "C++", { { name = "Viewer", kind = "struct" } })
    test.equal(index:complete("Viewer", "main.cpp").Viewer.tag.kind, "struct")
    index:replace("viewer.h", nil)
    index:replace("other.py", nil)
    test.is_nil(index.names.Viewer)
    test.equal(index:type_of("panel", "main.cpp"), "Viewer")
    test.equal(index:complete("V", "main.cpp").Viewer.tag.kind, "class")
    put(index, "more.cpp", "C++", { { name = "zoom", scope = "Viewer" } })
    index:replace("viewer.cpp", nil)
    test.ok(index:complete("Viewer", "main.cpp").Viewer)
    index:replace("more.cpp", nil)
    test.is_nil(index:complete("Viewer", "main.cpp").Viewer)
    test.is_nil(index.prefixes.vi)
  end)

  test.test("filters inferred scopes by language and skips anonymous and non-code names", function()
    local index = Index.new()
    put(index, "other.lua", "Lua", { { name = "open", scope = "Foreign" } })
    put(index, "current.c", "C", {
      { name = "state", scope = "__anon0b647ab20b03" },
      { name = "item", scope = "Some Title" }, { name = "path", scope = "src/file.c" }
    })
    test.is_nil(index:complete("Fo", "current.c").Foreign)
    test.is_nil(index:complete("__an", "current.c").__anon0b647ab20b03)
    test.is_nil(index:complete("Tit", "current.c").Title)
    test.is_nil(index:complete("c", "current.c").c)
  end)

  test.test("includes inherited methods once and resolves duplicate method names by scope", function()
    local index = Index.new()
    put(index, "inherit.py", "Python", {
      { name = "Base", kind = "class", inherits = "Child" },
      { name = "Child", kind = "class", inherits = "Base" },
      { name = "compute", scope = "Base" },
      { name = "draw", scope = "Child" },
      { name = "draw", scope = "Other" }
    })
    local items = index:complete("", "inherit.py", "Child")
    test.ok(items.compute)
    test.ok(items.draw)
    test.is_nil(items.Base)
    local definitions = index:definitions("draw", "inherit.py", "Child")
    test.equal(#definitions, 1)
    test.equal(definitions[1].scope, "Child")
  end)

  test.test("keeps order and missing parents in document outlines", function()
    local index = Index.new()
    put(index, "f.lua", "Lua", {
      { line = 7, name = "save", scope = "UI.Dialog" },
      { line = 2, name = "UI" },
      { line = 3, name = "open", scope = "UI.Dialog" }
    })
    local tags = index.files["f.lua"].tags
    local tree = Outline.items(tags)
    test.equal(#tree, 1)
    test.equal(tree[1].childs[1].childs[1].name, "open")
    test.equal(tree[1].childs[1].childs[2].name, "save")
    test.equal(index:search("", tags)[1].tag.line, 2)
    test.equal(index:search("Dialog.save")[1].tag.line, 7)
  end)

  test.test("bounds workspace results and retains a late exact match", function()
    local index, tags = Index.new(), {}
    for i = 1, 1000 do tags[i] = { name = "query" .. i } end
    tags[1001] = { name = "query" }
    put(index, "many.c", "C", tags)
    local results = index:search("query")
    test.equal(#results, 200)
    test.equal(results[1].text, "query")
  end)

  test.test("keeps exact completions outside the sample and above the result limit", function()
    local index, tags = Index.new(), {}
    for i = 1, 300 do tags[i] = { name = "query" .. i, signature = "()" } end
    put(index, "current.c", "C", tags)
    put(index, "api.c", "C", { { name = "query" }, { name = "q" } })
    test.equal(index:complete("q", "current.c").q.tag.path, "api.c")
    test.equal(index:complete("query", "current.c").query.tag.path, "api.c")
  end)

  test.test("tracks nested arguments across lines and ignores commas in strings", function()
    local index, doc = Index.new(), Doc()
    put(index, "a.py", "Python", { { name = "present" } })
    doc:insert(1, 1, "view.present(call(a, b),\n 'x,y', [1, 2], ")
    doc:set_selection(2, math.huge)
    local name, receiver, argument = Context.call(index, doc)
    test.equal(name, "present")
    test.equal(receiver, "view")
    test.equal(argument, 4)
  end)

  test.test("handles punctuation and UTF-8 in symbols and byte columns", function()
    local index, doc = Index.new(), Doc()
    put(index, "test.lisp", "Lisp", { { name = "get-name" } })
    doc:insert(1, 1, "(get-name élève)")
    test.equal(Context.symbol(index, doc, 1, 8), "get-name")
    test.equal(Context.symbol(index, doc, 1, 13), "élève")
    test.equal(Context.column("type UserId = User", "User"), 15)
  end)
end)
