local json = require "core.json"

local Tagfile = {}

-- Normalize documentation labels to identifiers. Only keep signatures which
-- were actually present in the source. DevDocs often uses () just as a marker.
local function documentation(entry, language)
  if type(entry) ~= "table" or type(entry.name) ~= "string" or #entry.name > 256 then return end
  local name, path = entry.name, tostring(entry.path)
  if (language == "C" or language == "C++") and path:match("^header/") then
    return name:match("<([^>]+)>") or name, "header"
  end
  if language == "Lua" and (entry.type == "API" or entry.type == "Auxiliary Library") then return end
  if (language == "C" or language == "C++") and
    (entry.type == "Language" or entry.type == "C language" or name:find("-", 1, true)) then return end
  local kind = name:match(" %((%w+)%)$")
  name = name:gsub(" %(%w+%)$", ""):gsub("^<([%w%-]+)>$", "%1")
  if name:match("%(%s*%)$") then
    name, kind = name:gsub("%(%s*%)$", ""), "function"
  elseif path:match("^function%.") then
    kind = "function"
  elseif path:match("^properties/") then
    kind = "property"
  end
  local scope, short = name:match("^(.-)[.:\\#]+([^.:\\#]+)$")
  if short then name = short end
  if scope == "" then scope = nil end
  if scope and scope:find("[^%w_$.:\\%-\128-\255]") then return end
  if not name:match("^[%a_$@\128-\255][%w_$!?%-\128-\255]*$") then return end
  local topic = type(entry.type) == "string" and entry.type or nil
  return name, kind or "symbol", scope, nil, nil, topic
end

-- Ignore file paths, search patterns and ex commands in external tags. A
-- library contributes completion metadata, never navigation or executable data.
local function extended(line)
  local name, rest = line:match('^([^\t]+)\t[^\t]+\t.+;"\t(.*)$')
  if not name then
    return line:match("^([^\t]+)\t[^\t]+\t%d+$")
  end
  local fields, kind = {}, rest:match("^([%w_]+)%s") or rest:match("^(%w+)$")
  for key, value in rest:gmatch("(%w+):([^\t]+)") do fields[key] = value end
  if fields.extras and fields.extras:find("reference", 1, true) then return end
  local scope = fields.scope and fields.scope:gsub("^[%w_]+:([^:])", "%1")
    or fields.class or fields.struct or fields.namespace or fields.module or fields.interface
  local typeref = fields.typeref and fields.typeref:gsub("^[^:]+:", "")
  return name, fields.kind or kind, scope, fields.signature, typeref, fields.category
end

local function pipe(line)
  local name, result, args = line:match("^([^|]+)|([^|]*)|([^|]*)")
  if not name then return end
  local scope = result:match("([%w_%.]+)%.$")
  if scope then result = args:match("%)%s*:%s*(.+)") end
  args = args:match("%b()")
  return name, args and "function" or "symbol", scope, args, result
end

-- Geany's TagManager uses byte-valued field delimiters starting at 200.
local function tagmanager(line)
  local name = line:match("^([^\200-\255]+)[\200-\255]")
  if not name then return end
  local args = line:match("\205([^\200-\255]+)")
  return name, args and "function" or "symbol", line:match("\206([^\200-\255]+)"),
    args, line:match("\207([^\200-\255]+)")
end

local function reader(data)
  local first = data:match("^[^\r\n]*")
  if first:find("format=pipe", 1, true) then return pipe end
  if first:find("format=tagmanager", 1, true) then return tagmanager end
  return extended
end

function Tagfile.read(data, emit, checkpoint)
  local parse, count = reader(data), 0
  for line in data:gmatch("[^\r\n]+") do
    if not line:match("^!_TAG_") and not line:match("^#") and #line < 16384 then
      local name, kind, scope, signature, typeref, category = parse(line)
      if name and #name <= 256 and not name:find("[%c%s]") then
        emit(name, kind or "symbol", scope, signature, typeref, category)
      end
    end
    count = count + 1
    if checkpoint and count % 512 == 0 then checkpoint() end
  end
end

local function clean(value)
  if value and value ~= "" and #value <= 1024 and not value:find("%c") then return value end
end

---Build a portable extended tags file. The source URL identifies the original
---database and the numeric address is a placeholder for a documentation entry.
function Tagfile.generate(language, source, data, checkpoint)
  local rows = {
    '!_TAG_FILE_FORMAT\t2\t/extended format/',
    '!_TAG_FILE_SORTED\t0\t/unsorted/',
    '!_TAG_PROGRAM_NAME\tpragtical-ctags\t/' .. source.url:gsub("%c", "") .. '/'
  }
  local seen = {}
  local function add(name, kind, scope, signature, typeref, category)
    if not clean(name) or name:find("%s") or name:sub(1, 1) == "!" then return end
    kind = clean(kind) or "symbol"
    local row = name .. '\t/unknown\t1;"\tkind:' .. kind .. "\tlanguage:" .. language
    if clean(scope) then row = row .. "\tscope:namespace:" .. scope end
    if clean(signature) then row = row .. "\tsignature:" .. signature end
    if clean(typeref) then row = row .. "\ttyperef:typename:" .. typeref end
    if clean(category) then row = row .. "\tcategory:" .. category end
    if not seen[row] then rows[#rows + 1], seen[row] = row, true end
  end
  if source.format == "devdocs" then
    local doc = json.decode(data)
    if type(doc) ~= "table" or type(doc.entries) ~= "table" then
      return nil, "Invalid DevDocs index"
    end
    for i, entry in ipairs(doc.entries) do
      add(documentation(entry, language))
      if checkpoint and i % 512 == 0 then checkpoint() end
    end
  else
    Tagfile.read(data, add, checkpoint)
  end
  if #rows == 3 then return nil, "No compatible tags in " .. source.id end
  return table.concat(rows, "\n") .. "\n", #rows - 3
end

return Tagfile
