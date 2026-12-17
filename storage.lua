local Storage = {}

-- Encode parser names identically for project files and installed libraries.
-- Windows reserves device names even when they have a .tags extension.
function Storage.language_key(language)
  local key = language:gsub("[^%w_+%-]", function(c)
    return string.format("%%%02x", c:byte())
  end)
  local upper = key:upper()
  if upper == "CON" or upper == "PRN" or upper == "AUX" or upper == "NUL"
    or upper:match("^COM[1-9]$") or upper:match("^LPT[1-9]$") then
    return string.format("%%%02x", key:byte()) .. key:sub(2)
  end
  return key
end

-- On Windows rename can refuse to replace an existing file. Keep the old
-- copy in the same directory until the new one is in place.
function Storage.replace(temp, path)
  local ok, err = os.rename(temp, path)
  if ok or PLATFORM ~= "Windows" then return ok, err end
  local info = system.get_file_info(path)
  if not info or info.type ~= "file" or info.symlink then return nil, err end
  local backup = temp .. ".bak"
  ok, err = os.rename(path, backup)
  if not ok then return nil, err end
  ok, err = os.rename(temp, path)
  if ok then
    os.remove(backup)
  elseif not os.rename(backup, path) then
    return nil, err .. " (previous copy saved in " .. backup .. ")"
  end
  return ok, err
end

return Storage
