local json = require "core.json"
local Locals = require "plugins.ctags.locals"

-- One Universal Ctags interactive process serves a scan and subsequent edits.
-- Requests name actual files or carry the exact bytes of an editor buffer.
local Client = {}
Client.__index = Client

-- GUI apps on macOS may see the system ctags but miss Homebrew's PATH.
function Client.default_command()
  if PLATFORM == "Mac OS X" or PLATFORM == "macOS" then
    for _, prefix in ipairs { "/opt/homebrew", "/usr/local" } do
      local path = prefix .. "/opt/universal-ctags/bin/ctags"
      local info = system.get_file_info(path)
      if info and info.type == "file" then return path end
    end
  end
  return "ctags"
end

local function arguments(options)
  local args = {
    options.command, "--quiet", "--options=NONE", "--guess-language-eagerly",
    "--kinds-C=+p", "--kinds-C++=+p"
  }
  for _, arg in ipairs(options.extra_args) do args[#args + 1] = arg end
  return args
end

local function list(options, option)
  local args = arguments(options)
  args[#args + 1] = option
  local proc, err = process.start(args, {
    background = PLATFORM == "Windows", stderr = process.REDIRECT_STDOUT
  })
  if not proc then return nil, err end
  proc.stdin:close()
  -- TODO: When Pragtical 3.17 ships, replace this loop with a protected
  -- proc.stdout:read("all", { timeout = 5, scan = 0.01 }). The 3.16.0
  -- release can lose buffered output on LuaJIT (fixed upstream in 0a703e74).
  local parts, deadline = {}, system.get_time() + 5
  while true do
    local chunk
    chunk, err = proc:read_stdout(65536)
    if not chunk then break end
    if system.get_time() > deadline then
      err = "Timed out querying Ctags parsers"
      break
    end
    if #chunk > 0 then parts[#parts + 1] = chunk else coroutine.yield(0.01) end
  end
  local data = table.concat(parts)
  if err or proc:wait(1000, 0.01) ~= 0 or data == "" then
    if proc:running() then proc:kill() end
    return nil, err or (data ~= "" and data or "Could not query Ctags parsers")
  end
  return data
end

-- Ask the configured executable, including any user-defined optlib parsers.
function Client.languages(options)
  local data, err = list(options, "--list-languages")
  if not data then return nil, err end
  local languages = {}
  for line in data:gmatch("[^\r\n]+") do
    local name = line:match("^(%S+)$") or line:match("^(%S+) %[disabled%]$")
    if name then languages[#languages + 1] = line end
  end
  return languages
end

-- Letters in imported tags files are parser-specific. Use the installed
-- parser definitions for both decoding these and requesting buffer locals.
function Client.kinds(options)
  local kinds, args = {}, {}
  local data = list(options, "--list-kinds-full=all")
  for line in (data or ""):gmatch("[^\r\n]+") do
    local lang, letter, kind, enabled = line:match("^(%S+)%s+(%S)%s+(%S+)%s+(%S+)")
    if lang and (enabled == "yes" or enabled == "no") then
      kinds[lang] = kinds[lang] or {}
      kinds[lang][letter] = kind
      if Locals.kinds[kind] and enabled == "no" then
        args[#args + 1] = "--kinds-" .. lang .. "=+" .. letter
      end
    end
  end
  return kinds, args
end

function Client.start(options, language, no_guests, local_args)
  local args = arguments(options)
  for _, arg in ipairs(local_args or {}) do args[#args + 1] = arg end
  if language then
    args[#args + 1] = "--languages=+" .. language
    args[#args + 1] = "--language-force=" .. language
  end
  -- Input-file tags tell us the language even for files with no definitions.
  for _, arg in ipairs {
    "--sort=no", "--fields=+nKSlpeEairt", no_guests and "--extras=+fr-gpq" or "--extras=+fgr-pq",
    "--output-format=json", "--_interactive"
  } do args[#args + 1] = arg end

  local proc, err = process.start(args, { background = PLATFORM == "Windows" })
  if not proc then error(options.command .. ": " .. err, 0) end
  return setmetatable({ proc = proc, language = language, local_options = local_args,
    diagnostics = "", buffer = "" }, Client)
end

function Client:close()
  if self.proc then
    self.proc.stdin:close()
    if self.proc:running() then self.proc:kill() end
    self.proc = nil
  end
end

local function add_tag(file, tag)
  if tag.language then file.languages[tag.language] = true end
  local extras = tag.extras or ""
  if extras:find("inputFile", 1, true) then
    file.language = tag.language
    return
  end
  if extras:find("anonymous", 1, true)
    or not tag.line
    or not tag.name or tag.name == "" or tag.name:find("[%c]")
  then return end

  -- Lua and some other parsers provide a declaration but no signature field.
  local pattern = tag.pattern
  if type(pattern) == "string" then
    pattern = pattern:gsub("^/%^?", ""):gsub("%$?/$", "")
      :gsub("\\([/\\])", "%1"):gsub("^%s+", ""):gsub("%s+$", "")
    if not tag.signature and (tag.kind == "function" or tag.kind == "method"
      or tag.kind == "macro" or tag.kind == "member") then
      local name = tag.name:gsub("(%W)", "%%%1")
      tag.signature = pattern:match(name .. "%s*(%b())")
    end
  end
  local reference = extras:find("reference", 1, true)
  local tags = reference and file.references or file.tags
  if not reference and Locals.is_local(tag) then
    if not file.state then return end
    file.locals = file.locals or {}
    if tag.scopeKind then
      file.local_scopes = file.local_scopes or {}
      file.local_scopes[tag.scopeKind] = true
    end
    tags = file.locals
  end
  tags[#tags + 1] = {
    name = tag.name, kind = tag.kind or "symbol", language = tag.language,
    line = tag.line, last = tag["end"], scope = tag.scope, scope_kind = tag.scopeKind, signature = tag.signature,
    typeref = tag.typeref and tag.typeref:gsub("^typename:", ""),
    access = tag.access, inherits = tag.inherits, roles = reference and tag.roles or nil,
    declaration = pattern or nil, path = file.path
  }
end

-- Universal Ctags 6.2.1's guest parser can crash on a PHP closing tag
-- followed by CRLF. Normalize only the copy sent to Ctags, keeping line
-- numbers intact. Most disk files can still be read directly by Ctags.
local function input_text(file, language, needs_buffer)
  local text = file.text
  local ext = file.filename:match("%.([^./\\]+)$")
  ext = ext and ext:lower()
  local php = language == "PHP" or (not language and ext and
    (ext:match("^php%d*$") or ext == "phtml"))
  if not text and (php or needs_buffer) then
    local handle = io.open(file.filename, "rb")
    if not handle then return needs_buffer and "" or nil end
    local sample = handle:read(4096) or ""
    if needs_buffer or sample:find("\r\n", 1, true) then
      text = sample .. (handle:read("*a") or "")
    end
    handle:close()
  end
  -- On Windows Ctags reads stdin in text mode. A CRLF pair counts as one
  -- byte there, so normalize before computing the interactive request size.
  if text and (php or PLATFORM == "Windows") then text = text:gsub("\r\n", "\n") end
  return text
end

-- Read both pipes while writing. A large source buffer can fill stdin at the
-- same time as tags for an earlier request fill stdout. Each "completed"
-- terminates one file, including unknown languages and empty documents.
function Client:generate(files, cancelled, first, last)
  first, last = first or 1, last or #files
  local parts = {}
  for i = first, last do
    local file = files[i]
    -- Unix paths can contain arbitrary bytes. JSON requires UTF-8. Keep
    -- the actual path in our index, sending a display name and file bytes.
    local invalid = not utf8.len(file.filename)
    local filename = invalid and file.filename:gsub("[\128-\255]", "_") or file.filename
    local request = { command = "generate-tags", filename = filename }
    local text = input_text(file, self.language, invalid)
    if text then request.size = #text end
    parts[#parts + 1] = json.encode(request) .. "\n"
    parts[#parts + 1] = text or ""
    file.tags, file.references, file.languages = {}, {}, {}
    file.language, file.locals, file.local_scopes = nil, nil, nil
  end
  local input, offset, current = table.concat(parts), 1, first
  local proc = self.proc
  local last_io = system.get_time()
  local deadline = last_io + 0.004
  while current <= last do
    if cancelled() then return false end
    local stderr = proc:read_stderr(16384)
    if stderr and stderr ~= "" then
      self.diagnostics = (self.diagnostics .. stderr):sub(-2048)
    end
    local data, err = proc:read_stdout(65536)
    if not data then
      local message = self.diagnostics ~= "" and self.diagnostics or err
        or "Universal Ctags exited. Check for +json and +interactive support."
      return nil, message, current
    end

    local written = 0
    if self.version and #data == 0 and offset <= #input then
      written, err = proc:write(input:sub(offset, offset + 65535))
      if not written then return nil, err, current end
      offset = offset + written
    end

    if #data > 0 then
      data = self.buffer .. data
      local start = 1
      while true do
        local stop = data:find("\n", start, true)
        if not stop then break end
        local row, msg = json.decode(data:sub(start, stop - 1))
        if type(row) ~= "table" then return nil, msg or "Invalid Ctags JSON", current end
        if row._type == "program" then
          self.version = row.version
        elseif row._type == "tag" then
          add_tag(files[current], row)
        elseif row._type == "completed" then
          files[current].text = nil
          current = current + 1
        elseif row._type == "error" then
          if not row.warning then return nil, row.message, current end
          self.warning = row.message
        end
        start = stop + 1
        if system.get_time() >= deadline then
          coroutine.yield(0)
          if cancelled() then return false end
          deadline = system.get_time() + 0.004
        end
      end
      self.buffer = data:sub(start)
    end

    local now = system.get_time()
    if written > 0 or #data > 0 then
      last_io = now
    elseif now - last_io > 5 then
      return nil, "Timed out waiting for Ctags", current
    else
      coroutine.yield(0.005)
      deadline = system.get_time() + 0.004
    end
  end
  return true
end

return Client
