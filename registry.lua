local http = require "core.http"
local json = require "core.json"

local Registry = {}

-- Only aliases and related APIs need entries here. Every parser can use
-- the entire catalog, including custom parsers unknown to this plugin.
local aliases = {
  ["C++"] = "cpp", Sh = "bash", Make = "gnu_make", EmacsLisp = "elisp",
  Java = "openjdk", Fortran = "gnu_fortran", Cobol = "gnu_cobol",
  GDScript = "godot", Tcl = "tcl_tk", AnsiblePlaybook = "ansible",
  SQL = "postgresql", Tex = "latex", CUDA = "cpp", ObjectiveC = "c",
  SCSS = "css", TeXBeamer = "latex", TclOO = "tcl_tk", TerraformVariables = "terraform",
  Rake = "ruby", RSpec = "ruby", GemSpec = "ruby", IPythonCell = "python",
  CobolFree = "gnu_cobol", CobolVariable = "gnu_cobol", LiterateHaskell = "haskell"
}
local related = {
  ["C++"] = { c = true }, JavaScript = { dom = true, node = true },
  TypeScript = { javascript = true, dom = true, node = true },
  HTML = { dom = true, javascript = true, css = true },
  PHP = { phpunit = true, composer = true }
}

local geany = {
  PHP = "std.php.tags", Python = "std.py.tags", C = "std99.c.tags"
}

-- Geany publishes this catalog as a wiki table. Only accept tag links on
-- the wiki itself and GitHub raw file hosts. Never follow arbitrary markup.
local extensions = {
  cpp = "C++", cs = "C#", js = "JavaScript", py = "Python", rb = "Ruby",
  rs = "Rust", latex = "Tex", cl = "OpenCL"
}

function Registry.geany(language, html)
  local choices, others, seen = {}, {}, {}
  for link in html:gmatch('href="([^"]+%.tags)"') do
    local url = link:gsub("^/_media/", "https://wiki.geany.org/_media/")
      :gsub("^https://raw%.github%.com/", "https://raw.githubusercontent.com/")
    local file, ext = url:match("/([%w_.+%-]+%.([%w]+)%.tags)$")
    if file and not seen[file] and (url:match("^https://wiki%.geany%.org/_media/tags/")
      or url:match("^https://raw%.githubusercontent%.com/")
      or url:match("^https://gist%.githubusercontent%.com/")) then
      local target = extensions[ext] or ext
      local group = target:lower() == language:lower() and choices or others
      group[#group + 1] = {
        name = file .. " · Geany", id = "wiki-" .. file:sub(1, -6), format = "tags", url = url
      }
      seen[file] = true
    end
  end
  for _, source in ipairs(others) do choices[#choices + 1] = source end
  return choices
end

local function valid_slug(slug)
  return type(slug) == "string" and #slug <= 120 and slug:match("^[%w][%w_.+~-]*$")
end

-- Fetch only after a user request. Keep a bound on in-memory responses even
-- for chunked transfers and reject failed requests before parsing any data.
function Registry.fetch(url, done)
  if not url:match("^https://") then return done(nil, "Expected an HTTPS URL") end
  local chunks, size, limit = {}, 0, 16 * 1024 * 1024
  http.get(url, nil, {
    timeout = 30, decode_json = false,
    on_chunk = function(data)
      size = size + #data
      if size <= limit then chunks[#chunks + 1] = data end
    end,
    is_cancelled = function() return size > limit end,
    on_done = function(ok, err, _, info)
      if size > limit then return done(nil, "Library exceeds 16 MiB") end
      if not ok or not info or info.status ~= 200 then
        return done(nil, err or ("HTTP " .. tostring(info and info.status)))
      end
      done(table.concat(chunks))
    end
  })
end

function Registry.catalog(done)
  Registry.fetch("https://devdocs.io/docs.json", function(data, err)
    if not data then return done(nil, err) end
    local docs = json.decode(data)
    if type(docs) ~= "table" or #docs == 0 then return done(nil, "Invalid DevDocs catalog") end
    done(docs)
  end)
end

---@class ctags.source
---@field id string
---@field name string
---@field url string
---@field format "devdocs"|"tags"
---@field recommended? boolean
---@field slot? string Filename stem for a version-independent installation

---Return choices in catalog order within each group, preserving version order.
---@return ctags.source[]
function Registry.choices(language, docs, custom)
  local choices, others = {}, {}
  local target = aliases[language] or language:lower()
  local related_ids = related[language] or {}
  local more = {}
  for _, doc in ipairs(docs or {}) do
    if type(doc) == "table" and valid_slug(doc.slug) and type(doc.name) == "string" then
      local id = doc.slug:match("^[^~]+")
      -- DevDocs' Falcon refers to an unrelated Python framework.
      local matches = id == target or doc.name:lower() == language:lower()
      local group = matches and language ~= "Falcon" and choices
        or related_ids[id] and more or others
      local name = doc.name .. (doc.version and " " .. tostring(doc.version) or "")
      group[#group + 1] = {
        name = name .. " · DevDocs", id = doc.slug, format = "devdocs",
        recommended = group == choices and #choices == 0,
        url = "https://documents.devdocs.io/" .. doc.slug .. "/index.json"
      }
    end
  end
  if geany[language] then
    choices[#choices + 1] = {
      id = "geany-" .. language, name = language .. " signatures · Geany", format = "tags",
      recommended = true,
      url = "https://raw.githubusercontent.com/geany/geany/master/data/tags/" .. geany[language]
    }
  end
  for _, source in ipairs(custom and custom[language] or {}) do
    if valid_slug(source.id) and type(source.url) == "string" then
      choices[#choices + 1] = {
        id = "custom-" .. source.id, name = source.name or source.id,
        url = source.url, format = "tags", recommended = source.recommended
      }
    end
  end
  for _, group in ipairs { more, others } do
    for _, source in ipairs(group) do choices[#choices + 1] = source end
  end
  return choices
end

return Registry
