# AGENTS.md

## Project overview

This Lua plugin uses Universal Ctags to provide navigation, completion,
signature help and a Symbols panel in Pragtical. Keep it lightweight and
usable across every parser available in the configured Ctags executable.
Support depends on the information each parser emits.

Read `README.md` for the installation model, commands, settings and user-facing
limitations. Check the affected modules and tests before changing behavior.
Reproduce a bug with a small, self-contained fixture and add a regression test
that exercises the same path through the plugin.

## Code map

| File | Responsibility |
| --- | --- |
| `init.lua` | Plugin startup, settings, commands, shortcuts, menus and status items |
| `client.lua` | Parser discovery, process lifecycle, interactive protocol and tag normalization |
| `workspace.lua` | Project scans, open documents, scheduling, cancellation and recovery |
| `project.lua` | Per-language project tag files, cache validation and publication |
| `storage.lua` | Portable parser names and safe replacement of tag files and manifests |
| `index.lua` | Tag and file annotations, lookups, ranking, inheritance and search |
| `context.lua`, `locals.lua` | Identifier boundaries, receiver and type inference, calls, parameters and local scope |
| `imports.lua` | Import aliases, reference roles and module resolution against indexed files |
| `hints.lua`, `icons.lua` | Native autocomplete integration, symbol kinds, hover and signature help |
| `navigation.lua`, `outline.lua` | Jumps, history, pickers, references and the docked Symbols panel |
| `libraries.lua`, `builtins.lua` | Library installation, offline defaults, syntax symbols and separate library indexes |
| `registry.lua`, `tagfile.lua` | Source discovery, HTTP requests, documentation conversion and imported tag formats |
| `manifest.json` | Plugin identity, version and minimum Pragtical module version |

## Development environment

Use Pragtical 3.16 or later and Universal Ctags with both `+json` and
`+interactive`. The process tests use `Client.default_command()`. Check the
actual executable when diagnosing a missing parser, kind or field.

```sh
pragtical --version
ctags --version
ctags --quiet --options=NONE --list-languages
ctags --quiet --options=NONE --list-kinds-full=all
```

Pragtical loads this directory as `plugins.ctags`. For interactive development,
link the checkout to `USERDIR/plugins/ctags` and restart the editor after Lua
changes. Use a separate profile if that destination is occupied. Disable the
LSP plugin in the test profile because it registers overlapping commands,
shortcuts and completion hooks.

When checking editor APIs, consult the matching Pragtical source tree.
Use `docs/api/process.lua` and `docs/api/thread.lua` for native APIs,
`data/core/` for the Lua runtime, and `data/plugins/autocomplete.lua` and
`data/plugins/treeview.lua` for popup and panel behavior. The LSP, SCM and IDE
plugins are useful UI references. Keep this plugin independent of them.

## Platform compatibility

- Support Linux, Windows and macOS. Use `USERDIR` and `PATHSEP` for local
  paths. Keep forward slashes in URLs and serialized project tag paths.
  Open tag files in binary mode. Test spaces and Unicode in paths.
- On Windows, pass the executable path as one argument without shell quotes.
  Use `Storage.replace` for updates because `os.rename` can reject an existing
  destination. Preserve the previous file when publication fails.
- On macOS, GUI launches may miss Homebrew on `PATH`. Check both Homebrew
  prefixes for Universal Ctags and preserve an explicit executable setting.
  Verify shortcuts in Pragtical's keymap and keep commands reachable by menu.

## Parser and process changes

- Discover languages and kind letters through the configured executable,
  including trusted optlib definitions from `extra_args`. A letter can mean
  different things in different parsers. Preserve custom kind names, embedded
  language tags, shebang detection and per-document language overrides.
- Design features around available fields such as scope, signature, type,
  inheritance, roles and end line. Keep missing fields optional. Isolate any
  necessary parser workaround and test another parser through the shared path.
- Use Pragtical's `process.start` with an argument array. Keep Ctags protocol
  handling in `client.lua`. Each interactive request sends a JSON line and,
  for a buffer, exactly the declared number of bytes. A `completed` record
  ends one file, including a file that emitted no symbols.
- Normalize Windows CRLF buffer text before calculating the request size.
  Test another request on the same pipe after a CRLF buffer.
- Reuse the interactive process across requests. Handle partial writes and
  split JSON records. Drain stdout and stderr while writing stdin to avoid
  deadlocks. Yield regularly and time out stalled requests. Normalize only
  the input sent to Ctags and preserve the original file paths in the index.
- On a parser failure, retain completed files, retry the interrupted file
  without guest parsers, then resume the batch. Report a second failure and
  skip that file. Test startup errors, cancellation, restart and idle cleanup.

### Remove the discovery workaround when Pragtical 3.17 ships

The 3.16.0 release can return an empty string from `proc.stdout:read("all")`
on LuaJIT even when Ctags wrote data and exited successfully. Pragtical
[fixed this in 0a703e74](https://github.com/pragtical/pragtical/commit/0a703e744fd88a87be9a16a2eb48d404dd259a12).
Until 3.17 is released, `list()` in `client.lua` collects bounded chunks for
`--list-languages` and `--list-kinds-full=all`.

At release, call `proc.stdout:read("all", { timeout = 5, scan = 0.01 })`
inside `pcall` in place of that loop. Preserve error handling, exit status
checks and cleanup on timeout. Keep the interactive reads in
`Client:generate` because that process stays open between requests.
Run the parser discovery and editor tests against the 3.17 release and
review the minimum supported version in `init.lua`, `manifest.json` and
`README.md` before removing this note.

## Indexing and persistence

`init.lua` schedules `Workspace:run` with `core.add_thread`. Trace changes from
`Workspace:step` through `Client:generate` or a cache hit to `Index:replace`.
Keep the `ctags.file` and `ctags.tag` annotations in sync with the parser and
both sides of cache serialization. Update the cache format key in
`Project.new` when old records become incompatible.

- Prioritize open buffers. Check the document change ID, path, parser and
  active index before applying asynchronous results. Keep unsaved changes
  and function locals out of project files. Restore disk state on close.
- `project_tags` defaults to true. Each root stores extended tag files and
  `files.index` under `.pragtical/ctags/`. Honor ignore rules and size limits.
  Skip directory symlinks and generated caches. Only use cached paths that
  also appear in a fresh project walk.
- Validate file stamps and parser options. Rewrite affected languages through
  temporary files and publish the manifest last. A damaged or unwritable
  cache should leave indexing usable. Disabling persistence preserves the
  existing cache.
- Keep typing and search responsive. Use prefix and member indexes, bound
  result sets and yield during scans, cache I/O and long searches. Discard
  stale results after a rebuild or a new query. Measure before adding workers.

## Editor integration

Keep commands, predicates, keymaps, menus, `config.plugins.ctags` defaults,
`config_spec` and README examples consistent. Use Pragtical views and widgets.
Verify that optional integrations can be disabled. The Symbols panel opens
by default. Check that `show_symbols` takes effect without moving editor focus.

- Test typing and manual completion separately. Keep exact matches, rank
  tagged rows ahead of ordinary words and preserve useful word fallbacks.
  The ranking hook in `hints.lua` wraps `common.fuzzy_match`. Restrict its
  effects to lists containing marked Ctags items and check unrelated searches.
- Share the lookup context across completion, signatures, hover and navigation.
  Keep inferred types and import bindings local to the query. Resolve imports
  against indexed paths without executing source or loading arbitrary files.
  Test duplicate names across scopes, modules and namespaces, nested blocks,
  overrides, cycles and missing metadata. Verify both the selected suggestion
  and its jump destination. Check the highlighted parameter for overloaded calls.
- Keep icons and labels separate from insertion text. Verify exact acceptance,
  completion inside an identifier and both states of Autocomplete's info
  setting. If icon outlines change, regenerate `fonts/symbols.ttf` with
  `python3 fonts/generate.py` using fontTools and check the mapping in `icons.lua`.
- Prefer explicit parser scopes and ranges. Bound tokenizer fallbacks and
  test names inside and outside the declaring function. Keep tagged references
  separate from whole-word Project Search. Previewing a rename must leave
  files unchanged until the user confirms the replacement.

## Language libraries

Keep the registry available to every parser. Use the library picker when
there is no recommended source. Opening a file can offer a download. Start
network requests only after a user action. Use Pragtical's `core.http` client,
HTTPS and bounded responses. Never send source code or project paths.

- Keep DevDocs index conversion and Geany and Universal Ctags imports in
  `tagfile.lua`. Validate names and source IDs. Ignore external paths and
  editor commands in imported tags. Large conversions run in a worker that
  returns results over a channel. Keep editor state on the main thread.
- Publish validated files under `USERDIR/storage/ctags/<language>/`. Test
  installation, offline reuse, updates and removal. The standard DevDocs
  library follows the recommended version. Explicit selections stay pinned.
  Preserve the last good copy on failure.
- Library indexes feed completion, hover and signatures. Keep library entries
  out of project jumps, searches and rename targets.

## Testing and verification

Run these checks from the plugin root. Parse Lua files individually with
`luac`. Use the installed Pragtical executable for the runtime suite.
The following Unix shell example links the current code into a temporary
profile and copies the tests so their project cache stays outside the checkout.

```sh
(
  set -e
  for file in *.lua tests/*.lua
  do
    luac -p "$file"
  done
  scratch=$(mktemp -d)
  printf 'Test directory %s\n' "$scratch"
  export PRAGTICAL_USERDIR="$scratch/profile"
  mkdir -p "$PRAGTICAL_USERDIR/plugins" "$scratch/tests"
  ln -s "$PWD" "$PRAGTICAL_USERDIR/plugins/ctags"
  cp tests/*.lua "$scratch/tests/"
  cd "$scratch"
  SDL_VIDEO_DRIVER=dummy pragtical test tests
)
```

With a configured test profile, run the final command directly from the
plugin root. This can create `tests/.pragtical/ctags/`. On Windows, run
`pragtical.com test tests` with `ctags.exe` on `PATH`. An adjacent portable
`user` directory takes precedence over `PRAGTICAL_USERDIR`. Use a disposable
editor copy for isolated portable tests. Distinguish native runs from Wine
or simulated checks when reporting results.

Use the [rolling build](https://github.com/pragtical/pragtical/releases/tag/rolling)
to compare platforms against the current editor source. Record the Git
revision from `pragtical --version` because the release and rolling builds
can display the same version number.

Use `core.test` and extend the relevant suite.

| Suite | Coverage |
| --- | --- |
| `tests/client.lua` | Real Ctags processes, parser discovery, protocol framing and recovery |
| `tests/index.lua` | Ranking, scopes, inheritance, symbol boundaries and search |
| `tests/library.lua` | Registry matching, source validation and format conversion |
| `tests/editor.lua` | Editor commands, UI, document changes, caches and library lifecycle |

Use temporary fixtures and mock `core.http.get` for repeatable network tests.
Wait for observable state with a timeout. Restore hooks, settings, documents
and projects in teardown. Avoid assumptions about the number of installed
parsers or the contents of a developer's profile.

For a direct runtime check, use `pragtical run -n path/to/probe.lua` with an
isolated profile and a disposable project. Add `SDL_VIDEO_DRIVER=dummy` for
headless runs. The `-n` flag keeps the event loop running for `core.add_thread`.
Open documents with `core.open_doc` and `core.root_view:open_doc`. Send input
through `core.root_view:on_text_input`. Load `local command = require "core.command"`
and call `command.perform` to exercise commands. Ensure the probe exits on
success and failure. Inspect the rendered popup or panel for visual changes,
including its size, selection and focus.

For indexing changes, compare a fresh scan with a reopen of the same
mixed-language fixture. Use `ctags:status` to check cache hits, retries and
skips. Exercise edits, undo, save, close, file deletion, project switches and
`ctags:rebuild-index`. Check that navigation still works while indexing.

## Finishing a change

Keep edits scoped to the task and preserve unrelated work. Follow the existing
Lua style and update annotations when data shapes change. Keep the module
version in `init.lua` consistent with `manifest.json`. Document user-visible
changes and report the checks run, any failures and remaining limitations.
Keep generated project tags, downloaded libraries, test profiles, screenshots,
private source snippets and machine-specific paths out of the repository.
