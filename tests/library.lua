local test = require "core.test"
local json = require "core.json"
local Registry = require "plugins.ctags.registry"
local Tagfile = require "plugins.ctags.tagfile"

local function convert(language, data, format)
  local source = { id = "sample", format = format or "tags", url = "https://example.test/sample" }
  local tags, count = Tagfile.generate(language, source, data)
  test.ok(tags, count)
  local symbols, total = {}, 0
  Tagfile.read(tags, function(name, kind, scope, signature, typeref)
    symbols[name] = { kind = kind, scope = scope, signature = signature, typeref = typeref }
    total = total + 1
  end)
  test.equal(total, count)
  return symbols, tags
end

test.describe("Language libraries", function()
  test.test("keeps parser storage names portable and distinct", function()
    local key = require("plugins.ctags.storage").language_key
    test.equal(key("C++"), "C++")
    test.equal(key("C#"), "C%23")
    test.equal(key("Aux"), "%41ux")
    test.equal(key("lpt1"), "%6cpt1")
    test.equal(key("%41ux"), "%2541ux")
  end)

  test.test("matches parser aliases and custom languages against a versioned catalog", function()
    local docs = {
      { name = "C", slug = "c" }, { name = "C++", slug = "cpp" },
      { name = "Example", version = "2", slug = "example~2" },
      { name = "Example", version = "1", slug = "example~1" },
      { name = "Invalid", slug = "../wrong" }
    }
    local cpp = Registry.choices("C++", docs)
    test.equal(cpp[1].id, "cpp")
    test.ok(cpp[1].recommended)
    test.equal(#cpp, 4)
    local choices = Registry.choices("Example", docs)
    test.equal(choices[1].id, "example~2")
    test.not_ok(choices[2].recommended)
    local custom = Registry.choices("Anything", docs, {
      Anything = { { id = "myapi", url = "https://example.test/library.tags", recommended = true } }
    })
    test.equal(custom[1].id, "custom-myapi")
    test.equal(#custom, 5)
    test.ok(custom[1].recommended)
  end)

  test.test("restricts Geany catalog links and puts the current language first", function()
    local choices = Registry.geany("C++", [[
      <a href="/_media/tags/foo.c.tags">foo</a>
      <a href="https://wiki.geany.org/_media/tags/bar.cpp.tags">bar</a>
      <a href="https://raw.github.com/owner/repo/main/std.js.tags">js</a>
      <a href="https://example.test/tool.cpp.tags">untrusted</a>
    ]])
    test.equal(#choices, 3)
    test.equal(choices[1].id, "wiki-bar.cpp")
    test.match(choices[3].url, "^https://raw%.githubusercontent%.com/")
  end)

  test.test("converts DevDocs namespaces and headers and skips prose", function()
    local symbols = convert("C++", json.encode { entries = {
      { name = "std::vector::push_back" }, { name = "std::sort" },
      { name = "iostream", path = "header/iostream" },
      { name = "Language support" }, { name = "bad\ninjection" }
    } }, "devdocs")
    test.equal(symbols.push_back.scope, "std::vector")
    test.equal(symbols.sort.scope, "std")
    test.equal(symbols.iostream.kind, "header")
    test.is_nil(symbols.injection)
    test.is_nil(symbols.Language)
    local c = convert("C", json.encode { entries = {
      { name = "Standard library header <stdio.h>", path = "header/stdio" }
    } }, "devdocs")
    test.equal(c["stdio.h"].kind, "header")
  end)

  test.test("preserves scoped signatures without copying commands or file paths", function()
    local input = '!_TAG_FILE_FORMAT\t2\t/format/\n'
      .. 'connect\t/private\t/^function connect(.*)$/;"\tf\tclass:DB\tsignature:(string $host)\ttyperef:unknown:bool\n'
      .. 'connect\t/private\t1;"\tkind:f\tclass:DB\tsignature:(string $host)\ttyperef:unknown:bool\n'
      .. 'ignored\t/private\t1;"\tkind:variable\textras:reference\n'
    local symbols, output = convert("PHP", input)
    test.equal(symbols.connect.scope, "DB")
    test.equal(symbols.connect.signature, "(string $host)")
    test.equal(symbols.connect.typeref, "bool")
    test.is_nil(symbols.ignored)
    test.is_nil(output:find("/private", 1, true))
    test.is_nil(output:find("function connect", 1, true))
  end)

  test.test("reads Geany pipe and TagManager files", function()
    local js = convert("JavaScript", "# format=pipe\nround|[static] Math.|(x: number): number|\n")
    test.equal(js.round.scope, "Math")
    test.equal(js.round.signature, "(x: number)")
    test.equal(js.round.typeref, "number")
    local c = convert("C", "# format=tagmanager\nstrlen\2041024\205(const char *s)\2140\207size_t\n")
    test.equal(c.strlen.signature, "(const char *s)")
    test.equal(c.strlen.typeref, "size_t")
  end)

  test.test("rejects invalid or empty downloads", function()
    local source = { id = "invalid", url = "https://example.test/", format = "devdocs" }
    for _, data in ipairs { "<html>error", '{"entries":[]}', '{"entries":["bad"]}' } do
      test.is_nil(Tagfile.generate("Lua", source, data))
    end
    source.format = "tags"
    test.is_nil(Tagfile.generate("Lua", source, "no tags"))
  end)
end)
