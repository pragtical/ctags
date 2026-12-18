# Universal Ctags for Pragtical

Use [Universal Ctags](https://ctags.io/) for code navigation, completion and
signature help in [Pragtical](https://pragtical.dev/). One Ctags executable
serves all languages. No language servers or manual tags generation are needed.

> **Plugin conflict**
> This plugin conflicts with the [LSP plugin](https://github.com/pragtical/lsp).
> Both register keyboard shortcuts and provide completion, hover and navigation.
> Disable LSP in **Settings → Plugins**, then restart Pragtical before using Ctags.

## Installation

Use Pragtical 3.16 or later and Universal Ctags with both **+json** and
**+interactive** in the output of *ctags --version*. The plugin uses the
interactive protocol to parse unsaved text.

- **Linux** — Install Universal Ctags and make `ctags` available on `PATH`.
- **Windows** — Extract a [Universal Ctags Windows build](https://github.com/universal-ctags/ctags-win32/releases).
  Add its directory to `PATH` or select the full path to `ctags.exe` in the
  plugin settings. Enter paths with spaces without surrounding quotes.
- **macOS** — Install [Universal Ctags with Homebrew](https://formulae.brew.sh/formula/universal-ctags)
  using `brew install universal-ctags`. The plugin checks Homebrew's
  `universal-ctags` installation under `/opt/homebrew` and `/usr/local`
  before falling back to `ctags` on `PATH`.

To override the default, set **Settings → Plugins → Universal Ctags →
Executable** and run **Ctags: Rebuild Index**.

Place this directory at `USERDIR/plugins/ctags` in Pragtical's user folder.
Portable installations use the `user` folder beside the executable when it
exists. For development on Linux, run this from the checkout with the
destination free.

```sh
ln -s "$PWD" ~/.config/pragtical/plugins/ctags
```

Restart Pragtical and open a project. The status bar shows indexing progress.
The Symbols panel opens on the right by default. Turn off **Show Symbols
Panel** in **Settings → Plugins → Universal Ctags** to hide it at startup.
The setting takes effect immediately. **Alt+Shift+\\** toggles the panel
for the current session.
Try **Alt+Shift+S** and start typing a symbol name. **Alt+D** on a call takes
you to its definition. **Alt+Backspace** returns to the original position.

## Commands

The commands are available through **Tools → Universal Ctags** and the command
palette. On macOS, Pragtical maps Alt to Option and plugin Ctrl shortcuts to
Command. Use the menu if a system shortcut takes precedence.

| Shortcut | Command | Behavior |
| --- | --- | --- |
| Alt+D | ctags:goto-definition | Jump to a definition or indexed header, or choose among matches. |
| Alt+Shift+click | ctags:goto-definition-under-cursor | Look up the word under the mouse. |
| Alt+Shift+D | ctags:goto-implementation | Show direct and indirect derived types or definitions excluding prototypes and declarations. |
| Alt+Backspace | ctags:go-back | Return to the previous jump location. |
| Ctrl+Space | ctags:complete | Suggest names, including members of known scopes. |
| Ctrl+Shift+Space | ctags:show-signature | Show signatures and the current argument number. |
| Alt+A | ctags:show-symbol-info | Show scope, kind, location and available type details. |
| Alt+S | ctags:view-document-symbols | Filter the current file's symbols in source order. |
| Alt+Shift+S | ctags:find-workspace-symbol | Fuzzy search names and qualified names across all open projects. |
| Alt+Shift+\\ | ctags:toggle-symbols-tree | Toggle the docked document outline. |
| Ctrl+Alt+Shift+\\ | ctags:focus-symbols-tree | Open and focus the outline. |
| Alt+F | ctags:find-references | Start a case-sensitive, whole-word project search. |
| Alt+R | ctags:preview-rename | Preview a whole-word replacement in Project Search. |
| | ctags:goto-type-definition | Jump to a declared or inferred type in the workspace. |
| | ctags:view-document-references | Browse reference tags such as includes and imports in this document. |
| | ctags:find-tagged-references | Find references reported by parsers across the workspace. |
| | ctags:select-language | Choose any installed Ctags parser for the current buffer or return to automatic detection. |
| | ctags:download-language-tags | Install recommended libraries for the active file or open the library picker. |
| | ctags:update-language-tags | Refresh the active language's downloaded files. |
| | ctags:add-library | Select a particular library or version from the catalogs. |
| | ctags:remove-library | Select a downloaded library to delete from the current language. |
| | ctags:status | Show the index status and symbol count. |
| | ctags:rebuild-index | Rescan the workspace and restart Ctags with current options. |

In the tree, filter by symbol name, signature or kind. Use **Tab** to switch
between the tree and filter. Use the arrow keys to navigate, **Enter** to jump
and **Escape** to return to the editor.

Completion uses Pragtical's bundled Autocomplete plugin. Type a prefix or a
known receiver followed by a dot, colon or arrow. Press **Tab** to accept a
suggestion. Hover over a symbol for details. Signature help appears while typing
a call when a signature is available. Select text before a lookup to use the
exact spelling of an unusual symbol.

Automatic completion lists Ctags matches ahead of ordinary words. A fully
typed symbol keeps its icon and details at the top of the list. Pressing
**Tab** on the exact match dismisses the popup without rewriting the name.
For partial names, the plugin favors visible locals, imported symbols and
nearby definitions. It also considers case and how much of the name you typed.

### Imports, types and inheritance

Completion, symbol information, signature help and navigation use the same
context. For example, if `calc` comes from `require "tools.math_utils"`,
typing `calc.` suggests functions from the matching module. **Alt+D** on
`calc.square` can then jump to that module even when another file also
defines `square`.

The plugin uses Ctags reference roles and recognizes common one-line forms of
`import`, `from`, `require`, `use`, `source` and `#include`. It looks for
matching files in the index, preferring relative paths. It never runs project
code to resolve an import. Text matching covers the first 512 lines before
the cursor. Dynamic imports, package search paths and re-exports can require
manual navigation.

Member completion follows declared types, simple annotations, constructor
assignments, aliases and short chains such as `factory.create().layout.`.
For a known type, it includes inherited members, skips private members of
base classes and prefers the nearest override. A fully qualified scope can
distinguish types with the same name in different namespaces.

As you type a call, signature help highlights the current parameter and
shows overloads that accept that argument position when available. It
ignores commas inside quoted strings, nested calls and collections. This
doesn't check the types of the arguments you supply.

### Symbol kinds

Some parsers report a member such as `utf8extra.byte` without a separate
definition for `utf8extra`. The plugin suggests the scope name as you type
and shows which member it came from. It uses the parser's reported kind
when available and **Scope** otherwise. An explicit definition takes
precedence. In the Symbols panel, a folder marks a group whose kind is
unknown. Click an inferred group to expand or collapse its members.

Ctags suggestions show a colored icon and a kind such as **Function**,
**Class**, **Local** or **Parameter**. The Symbols panel uses the same icons.
Ordinary words keep Pragtical's own icon. With Autocomplete's **Hide Items Info**
enabled, Ctags includes the kind beside its icon. Hiding both icons and info
leaves just the names. These display settings never change the text inserted.

The plugin uses the kind names reported by each parser. Custom and uncommon
kinds keep their labels and use a generic tag icon. For imported files that
use single-letter kinds, the plugin looks up each letter in the active
parser's definitions. For example, *f* means function in Lua and field in C#.

### Local variables and parameters

Type a variable prefix or press **Ctrl+Space**. Typing
**$** also requests matching locals when it starts a variable name.
**Alt+D** jumps to a matching local declaration.
The plugin asks your Ctags build which parsers can emit
local variables and parameters. These additional tags are requested only
for open documents.

For example, Universal Ctags 6.2.1 reports locals and parameters for C,
C++, Python and TypeScript. When a parser omits information, the plugin
can extract simple parameter names from signatures, use a method's line
range to match locals without a scope, and use the editor's tokenizer to
recognize common declarations and block boundaries.

The Lua parser in Universal Ctags 6.2.1 only tags functions. In an open
Lua file, the plugin also recognizes `local` declarations at file level
and inside blocks. For example, `local threads_pending = false` makes
`threads_pending` available in later functions in the same file. The same
fallback recognizes common `let`, `var`, `val` and `const` declarations in
brace-based languages with matching syntax definitions. Explicit Ctags
definitions take precedence. Inferred locals stay out of project searches
and saved tag files.

The plugin tracks enclosing functions and blocks so that a captured variable
remains visible inside a nested function and a shadowed local reappears after
the inner block ends. The scope check is approximate. To keep typing responsive,
file-level inference scans up to 4,096 lines and 512 KiB before the cursor.
Complex closures, destructuring and incomplete code can lead to
missing or extra suggestions. Pragtical's
Autocomplete plugin can also offer words found elsewhere in the document.

## Standard libraries

Open a file and click **Get Lua tags**, **Get PHP tags** or the corresponding
offer in the status bar. This downloads the recommended data for the current
Ctags language, generates extended-format tag files and enables them immediately.
If there is no match, choose a library from the picker. No requests are made
until you ask for a download. The plugin uses Pragtical's **core.http** client.
Source code and project paths stay on your machine.

The plugin reads the live [DevDocs catalog](https://devdocs.io/docs.json) and
generates tags from the selected documentation index. The one-click option
follows the first matching version in the catalog. For C, PHP and Python it
also downloads [Geany's standard library files](https://github.com/geany/geany/tree/master/data/tags)
for additional signatures. The plugin keeps a small set of common names for C,
C++, CSS, JavaScript, Lua and PHP available offline from the start. It also
uses keywords from installed Pragtical syntax definitions.

Try **Ctrl+Space** after typing *array_ma* in PHP, *table.ins* in Lua,
*Math.ab* in JavaScript, or *background-col* in CSS. In C and C++ try
`#include <std` or `#include <iostre`. Header suggestions are restricted to
include directives. In ordinary C++ code try *std::vect* or *std::so*.

Under **Tools → Universal Ctags** you can manage the active language's files.

- **Update Language Tags** fetches fresh data for the installed libraries.
  The default library follows the latest matching catalog version. A version
  selected with **Add Library** stays pinned to its catalog entry. A failed
  download or invalid index leaves the previous file in place.
- **Add Library** lets you search all DevDocs entries, including additional
  packages such as Node.js. Choose **Browse Geany tag files** to search
  compatible HTTPS links from the [Geany wiki](https://wiki.geany.org/tags/start).
  Community files vary in age and availability.
- **Remove Library** removes the chosen downloaded file. The offer returns
  when no downloaded files remain. Disable **Offer standard library downloads**
  in Settings to hide it.

Files live in `USERDIR/storage/ctags/<language>/`. For example, a default Lua
installation creates *~/.config/pragtical/storage/ctags/Lua/standard.tags*
on Linux. Reopening a language loads its files from disk. Library symbols
appear in completion, symbol information and signature help. They stay out
of project searches and jumps. The generated files contain a placeholder
address for each API entry. They can be inspected with **readtags**.

Every Ctags parser can use the registry. Public catalogs cover a subset of
languages and library versions. Documentation indexes often give only names
and categories. Some entries describe concepts and may appear as suggestions.
Signatures depend on the source. The plugin accepts Universal Ctags extended
files and Geany's pipe and TagManager formats. To supply your own library,
set local paths or HTTPS sources using exact names from **Select Language**.
Use **Rebuild Index** to reload local files after changing them.

```lua
local config = require "core.config"
config.plugins.ctags = config.plugins.ctags or {}
config.plugins.ctags.libraries = {
  ["C++"] = { "/path/to/sdk.tags" },
  Lua = { "/path/to/framework.tags" }
}
config.plugins.ctags.registry = {
  Lua = {
    { id = "engine", name = "Engine API", url = "https://example.org/engine.tags" }
  }
}
```

Use a stable ID for each custom download. Set *recommended = true* to include
it in the one-click download. Each response is limited to 16 MiB. To build a
local database from an SDK or stubs, run Universal Ctags against trusted files.

```sh
ctags --options=NONE --fields=+KSl --kinds-C++=+p -R -f sdk.tags /path/to/include
```

## Language support and limits

The plugin asks the installed binary to detect languages, including embedded
languages, filename conventions and shebangs. It has no language allowlist.
**Select Language** reads *ctags --list-languages*, including custom parsers and
parsers marked disabled by Ctags. Selecting a disabled parser explicitly enables
it for this document. The override lasts until the document closes. It also
works on untitled buffers. Automatic detection uses the file name or suggested
extension and the enabled parsers.

Features vary by parser. For example, Ctags can report inheritance and method
visibility in Python, prototypes and types in C++, and scoped function names
in Lua. The plugin can extract a missing signature from a one-line declaration.
Receiver matching and argument counting are heuristics. Overloads and same-name
symbols may require choosing a destination. The workspace picker shows up to
200 matches at a time.

**Reference tags** cover only roles emitted by the parser. **Alt+F** and
**Alt+R** use Pragtical's built-in Project Search on disk. They can include
unrelated names, comments and strings. Save edits first, review the matches
and deselect unrelated replacements before confirming. Opening the rename
preview makes no edits. Ctags does not provide compiler diagnostics, semantic
refactoring, formatting or code actions.

## Indexing and configuration

**Save project tag files** is enabled by default. Each project gets a
`.pragtical/ctags/` directory with per-language files such as `PHP.tags`,
`CSS.tags` and `C++.tags`. They use extended Ctags format with numeric line
addresses and paths relative to the tag file. The accompanying `files.index`
records file sizes, modification times and parser options. Keep this directory
out of version control. It can contain source declarations.

On reopening a project the plugin reuses unchanged tags and parses new or
changed files. A missing or damaged cache is rebuilt. Saved changes refresh
the affected languages. Unsaved changes stay in memory and take precedence
in the editor. **Rebuild Index** forces a fresh scan, including after updating
the Ctags executable or changing an optlib file. Turn off **Save project tag
files** in Settings to stop reading and writing these files. Existing caches
are left on disk.

The plugin walks the open project roots using Pragtical's ignore rules and
file size limit. It skips directory symlinks and its own cache directory.
It also indexes explicitly opened files outside the project.
Edits are indexed after a short pause. Saving, undoing, closing a buffer or
changing the project roots refreshes the relevant state. Use **Rebuild Index**
after external changes to closed files, a branch switch or changes to parser
options.

Pragtical's process API starts Ctags directly and exchanges JSON and buffer
bytes over pipes. Indexing and large workspace searches yield to the editor.
The plugin keeps an in-memory lookup index while the project is open. If a
parser fails or stops responding, the plugin retries that file with embedded
language parsing disabled. A second failure skips the file and logs a warning.
**Index Status** reports cached files, recoveries and skips. The process exits
after five idle seconds and starts again when needed.

The following settings can be set in your Pragtical user module. Omit
`command` to keep automatic Homebrew detection on macOS.

```lua
local config = require "core.config"
config.plugins.ctags = {
  command = "ctags",
  extra_args = {},
  update_delay = 0.4, -- seconds
  autocomplete = true,
  signature_help = true,
  mouse_hover = true,
  show_symbols = true,
  project_tags = true,
  offer_libraries = true,
  libraries = {},
  registry = {}
}
```

The plugin starts Ctags with **--options=NONE** for predictable results. To
add a trusted optlib parser, map an extension or enable extra kinds, pass each
Ctags option as a separate string. This example maps *.mylua* to Lua.

```lua
config.plugins.ctags.extra_args = { "--map-Lua=+.mylua" }
```

Use an absolute path for **--options=/path/to/mylanguage.ctags**. Leave the
output format, sorting, interactive protocol and input files to the plugin.

## Testing

With the plugin linked and Universal Ctags on PATH, run the suite from this
directory. The tests use Pragtical's Lua runtime, its editor widgets and real
Ctags processes. Library tests use temporary files and simulated HTTP responses.

```sh
SDL_VIDEO_DRIVER=dummy pragtical test tests
```

On Windows, use `pragtical.com test tests`. See [AGENTS.md](AGENTS.md) for
instructions on testing with an isolated profile.
