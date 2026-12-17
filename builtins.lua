-- Small offline defaults, supplemented by syntax keywords and installed tags.
-- Keep these independent of the Lua runtime used to run Pragtical.
local defaults = {
  Lua = {
    module = "coroutine debug io math os package string table utf8",
    ["function"] = [[assert collectgarbage dofile error getmetatable ipairs load loadfile
      next pairs pcall print rawequal rawget rawlen rawset require select setmetatable
      tonumber tostring type xpcall io.open io.read io.write math.abs math.ceil math.floor
      math.max math.min math.random math.sqrt os.clock os.date os.time string.byte string.char string.find
      string.format string.gmatch string.gsub string.len string.lower string.match string.rep string.reverse
      string.sub string.upper table.concat table.insert table.remove table.sort table.unpack]],
    signatures = { ["table.insert"] = "(list, [pos,] value)", ["table.remove"] = "(list [, pos])",
      ["string.format"] = "(formatstring, ...)", require = "(modname)", print = "(...)" }
  },
  PHP = {
    ["function"] = [[array_filter array_keys array_map array_merge array_pop array_push array_reduce array_slice
      array_values count date explode file_exists file_get_contents file_put_contents htmlspecialchars
      implode in_array is_array is_string json_decode json_encode preg_match preg_replace print_r printf
      sprintf str_contains str_repeat str_replace strlen strpos strtolower strtoupper substr trim var_dump]],
    signatures = { strlen = "(string $string)", count = "(Countable|array $value, int $mode = COUNT_NORMAL)",
      array_map = "(?callable $callback, array $array, array ...$arrays)" }
  },
  JavaScript = {
    class = "Array Boolean Date Error Map Number Object Promise RegExp Set String Symbol",
    object = "JSON Math console document window",
    ["function"] = "fetch parseFloat parseInt setInterval setTimeout",
    method = [[Array.from Array.isArray Date.now JSON.parse JSON.stringify
      Math.abs Math.ceil Math.floor Math.max Math.min Math.random Math.round Object.entries
      Object.keys Object.values Promise.all Promise.resolve console.log
      document.getElementById document.querySelector]]
  },
  CSS = {
    property = [[align-items background background-color border border-radius box-sizing color display flex flex-direction
      font font-family font-size font-weight gap grid grid-template-columns height justify-content line-height margin
      margin-bottom margin-left margin-right margin-top max-width min-height overflow padding position text-align
      transform transition width z-index]]
  },
  C = {
    ["function"] = [[calloc exit fclose fgets fopen fprintf fread free fwrite main malloc memcpy memset printf puts
      realloc scanf snprintf sprintf strcmp strcpy strlen strstr]],
    keyword = "sizeof",
    variable = "stderr stdin stdout",
    header = [[assert.h complex.h ctype.h errno.h fenv.h float.h inttypes.h iso646.h limits.h locale.h math.h
      setjmp.h signal.h stdalign.h stdarg.h stdatomic.h stdbool.h stddef.h stdint.h stdio.h stdlib.h stdnoreturn.h
      string.h tgmath.h threads.h time.h uchar.h wchar.h wctype.h]],
    signatures = { printf = "(const char *format, ...)", strlen = "(const char *s)" }
  },
  ["C++"] = {
    namespace = "std",
    variable = "std.cerr std.cin std.cout",
    ["function"] = "std.endl std.find std.make_shared std.make_unique std.move std.printf std.sort",
    type = [[std.array std.map std.pair std.set std.shared_ptr std.string std.string_view
      std.unique_ptr std.unordered_map std.vector]],
    header = [[algorithm array cassert cctype cmath cstddef cstdint cstdio cstdlib cstring deque filesystem
      format fstream functional iomanip iostream iterator limits list map memory mutex numeric optional queue
      ranges set span sstream stack string string_view thread tuple type_traits unordered_map unordered_set
      utility variant vector]]
  }
}

return function(language, emit)
  local function add(t)
    if not t then return end
    for kind, words in pairs(t) do
      if type(words) == "string" then
        for word in words:gmatch("%S+") do
          local scope, name
          if kind ~= "header" then scope, name = word:match("^(%w+)%.(.+)$") end
          emit(name or word, kind, scope, t.signatures and t.signatures[word])
        end
      end
    end
  end
  if language == "C++" then add(defaults.C) end
  if language == "TypeScript" then add(defaults.JavaScript) end
  if language == "SCSS" then add(defaults.CSS) end
  add(defaults[language])
end
