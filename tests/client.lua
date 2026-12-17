local test = require "core.test"
local Client = require "plugins.ctags.client"
local Workspace = require "plugins.ctags.workspace"
local core = require "core"

local options = { command = Client.default_command(), extra_args = {} }

local function request(filename, text)
  return { path = filename, filename = filename, text = text }
end

local function generate(ctx, files, language)
  ctx.client = Client.start(options, language)
  test.ok(ctx.client:generate(files, function() return false end))
end

local function find(file, name)
  for _, tag in ipairs(file.tags) do
    if tag.name == name then return tag end
  end
  error("Missing tag " .. name .. " in " .. file.filename)
end

test.describe("Universal Ctags process", function()
  test.after_each(function(ctx)
    if ctx.client then ctx.client:close() end
    if ctx.path then os.remove(ctx.path) end
  end)

  test.test("normalizes PHP CRLF on disk and in buffers without changing source files", function(ctx)
    ctx.path = core.temp_filename(".php")
    local source = "<?php\r\nfunction diskFunction() {}\r\n?>\r\n"
    local out = assert(io.open(ctx.path, "wb"))
    out:write(source)
    out:close()
    local disk = request(ctx.path)
    local buffer = request("test.PHP", source:gsub("diskFunction", "bufferFunction"))
    local guest = request("guest.php", "<?php echo 1; ?>\r\n<script>function jsGuest() {}</script>\r\n")
    local css = request("site.css", ".afterPHP { color: red; }\n")
    generate(ctx, { disk, buffer, guest, css })
    test.equal(find(disk, "diskFunction").line, 2)
    test.equal(find(buffer, "bufferFunction").line, 2)
    test.equal(find(guest, "jsGuest").language, "JavaScript")
    test.equal(css.language, "CSS")
    local check = assert(io.open(ctx.path, "rb"))
    test.equal(check:read("*a"), source)
    check:close()
  end)

  test.test("uses Unicode disk paths and keeps CRLF buffers aligned across requests", function(ctx)
    ctx.path = core.temp_filename("-résumé 界.lua")
    local out = assert(io.open(ctx.path, "wb"))
    out:write("function onDisk() end\r\n")
    out:close()
    local disk = request(ctx.path)
    local buffer = request("test.lua", "-- comment\r\nfunction inBuffer() end\r\n")
    local next_file = request("next.py", "def after_crlf(): pass\n")
    generate(ctx, { disk, buffer, next_file })
    test.equal(find(disk, "onDisk").path, ctx.path)
    test.equal(find(buffer, "inBuffer").line, 2)
    test.equal(find(next_file, "after_crlf").language, "Python")
  end)

  test.test("keeps non-UTF-8 paths out of JSON and preserves following responses", function(ctx)
    local path = "dir/I\226/file.php"
    local php = request(path, "<?php function firstPHP() {}\n")
    local css = request("next.css", ".after { display: block; }\n")
    generate(ctx, { php, css })
    test.equal(find(php, "firstPHP").path, path)
    test.equal(css.language, "CSS")
  end)

  test.test("recovers a failed request and keeps both sides of the batch", function(ctx)
    local w = Workspace.new(options)
    local batch = {
      request("first.lua", "function first() end\n"),
      request("second.php", "<?php function middle() {}\n"),
      request("third.html", "<script>function last() {}</script>\n")
    }
    local interrupted = Client.start(options)
    ctx.client = interrupted
    function interrupted:generate(files, cancelled)
      test.ok(Client.generate(self, files, cancelled, 1, 1))
      self.proc:kill()
      self.proc:wait(1000, 0.01)
      return Client.generate(self, files, cancelled, 2, 3)
    end
    w.client = interrupted
    test.ok(w:generate(batch, nil, function() return false end))
    ctx.client = w.client
    test.equal(w.recovered, 1)
    test.equal(w.skipped, 0)
    test.equal(find(batch[1], "first").language, "Lua")
    test.equal(find(batch[2], "middle").language, "PHP")
    test.equal(find(batch[3], "last").language, "JavaScript")
  end)

  test.test("enumerates installed parsers including custom language definitions", function()
    local list, err = Client.languages {
      command = options.command, extra_args = { "--langdef=PragticalTest" }
    }
    test.ok(list, err)
    test.contains(list, "Lua")
    test.contains(list, "C++")
    test.contains(list, "PragticalTest")
  end)

  test.test("handles guest tags, shebangs, empty files and non-ASCII paths in one stream", function(ctx)
    local lua = request("dír/a file.lua", "-- 😀\nfunction Widget:label(text) end\n")
    local html = request("embed.html", "<script>function inside() {}</script>\n")
    local py = request("bin/tool", "#!/usr/bin/env python\ndef outside(a): pass\n")
    local rust = request("lib.rs", "fn another(y: i32) -> i32 { y }\n")
    local empty = request("empty.c", "")
    generate(ctx, { lua, html, empty, request("no.extxyz", "none"), py, rust })
    local tag = find(lua, "label")
    test.equal(tag.line, 2)
    test.equal(tag.scope, "Widget")
    test.equal(tag.signature, "(text)")
    test.equal(tag.path, lua.filename)
    test.equal(find(html, "inside").language, "JavaScript")
    test.equal(html.language, "HTML")
    test.ok(html.languages.HTML)
    test.ok(empty.languages.C)
    test.equal(empty.language, "C")
    test.equal(#empty.tags, 0)
    test.equal(find(py, "outside").language, "Python")
    test.equal(find(rust, "another").language, "Rust")
  end)

  test.test("reports reference roles separately from definitions and includes inheritance", function(ctx)
    local py = request("sample.py", "from collections import deque\nclass Child(Parent):\n  def go(self, x): pass\n")
    generate(ctx, { py })
    test.equal(find(py, "Child").inherits, "Parent")
    test.equal(find(py, "go").access, "public")
    test.equal(#py.tags, 2)
    test.equal(#py.references, 2)
    test.equal(py.references[2].name, "deque")
    test.equal(py.references[2].roles, "imported")
  end)

  test.test("forces the selected parser for an untitled buffer", function(ctx)
    local file = request("unsaved", "function chosen() end")
    generate(ctx, { file }, "Lua")
    test.equal(find(file, "chosen").kind, "function")
  end)

  test.test("preserves C++ prototypes, definitions, access and type names", function(ctx)
    local file = request("shapes.cpp", [[
class Shape { public: int area(); };
int Shape::area() { return 1; }
Shape example;
]])
    generate(ctx, { file })
    local kinds = {}
    for _, tag in ipairs(file.tags) do
      if tag.name == "area" then kinds[tag.kind] = tag end
    end
    test.equal(kinds.prototype.access, "public")
    test.equal(kinds["function"].scope, "Shape")
    test.equal(find(file, "example").typeref, "Shape")
  end)

  test.test("streams large requests and responses and reuses the process", function(ctx)
    local lines = {}
    for i = 1, 1500 do lines[i] = "function hello" .. i .. "(n) return n end\n" end
    local first = request("many.lua", table.concat(lines))
    local second = request("more.lua", ("-- abc\n"):rep(20000) .. "function last() end\n")
    generate(ctx, { first, second })
    test.equal(#first.tags, 1500)
    test.equal(find(second, "last").line, 20001)
    local third = request("next.lua", "function reused() end\n")
    test.ok(ctx.client:generate({ third }, function() return false end))
    test.equal(#third.tags, 1)
    local proc = ctx.client.proc
    ctx.client:close()
    proc:wait(2000, 0.01)
    test.not_ok(proc:running())
  end)

  test.test("reports an unavailable executable without hanging", function(ctx)
    local ok = pcall(function()
      ctx.client = Client.start { command = core.temp_filename("-nonexistent"), extra_args = {} }
      ctx.client:generate({ request("a.py", "") }, function() return false end)
    end)
    test.not_ok(ok)
  end)
end)
