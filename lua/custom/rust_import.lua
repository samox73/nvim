-- Fuzzy-find any public item of the project's direct dependencies by its full
-- path (e.g. "nommap" -> nom::combinator::map), preview its docs, and on
-- <CR> insert the name at the cursor plus a `use` line.
--
-- Index source: rustdoc JSON (`cargo doc` with `--output-format json`), which
-- needs a nightly toolchain. The JSON format is unstable; written against
-- format_version 61.
local M = {}

local KINDS = {
  ['function'] = true,
  struct = true,
  enum = true,
  union = true,
  trait = true,
  trait_alias = true,
  type_alias = true,
  constant = true,
  static = true,
  macro = true,
  proc_macro = true,
  module = true,
}

local function mtime(path)
  local stat = vim.uv.fs_stat(path)
  return stat and stat.mtime.sec or nil
end

--- Walks the public module tree of each crate in `crates` and returns a list
--- of { path, name, kind, docs }. Re-exports (`pub use`, including globs and
--- re-exports from other crates) are followed, so paths are the ones you can
--- actually import, not the private definition paths.
function M.build(doc_dir, crates)
  local docs = {}
  local function load(crate)
    if docs[crate] == nil then
      local file = io.open(('%s/%s.json'):format(doc_dir, crate))
      docs[crate] = false
      if file then
        local ok, doc = pcall(vim.json.decode, file:read '*a', { luanil = { object = true, array = true } })
        file:close()
        docs[crate] = ok and doc or false
      end
    end
    return docs[crate] or nil
  end

  local resolve

  local function child(doc, module, name)
    for _, id in ipairs(module.inner.module.items) do
      local item = doc.index[tostring(id)]
      if item and item.name == name then
        return item, doc
      end
      local use = item and item.inner.use
      if use and not use.is_glob and use.name == name and use.id then
        return resolve(doc, use.id)
      end
    end
  end

  --- Item for `id`, looked up in `doc` or, for items of another crate, in
  --- that crate's JSON by descending its module tree along the item's path.
  function resolve(doc, id)
    local item = doc.index[tostring(id)]
    if item then
      return item, doc
    end
    local summary = doc.paths[tostring(id)]
    local other = summary and load(summary.path[1])
    if not other then
      return nil, nil, summary and summary.kind
    end
    local odoc = other
    item = other.index[tostring(other.root)]
    for i = 2, #summary.path do
      if not (item and item.inner.module) then
        return nil, nil, summary.kind
      end
      item, odoc = child(odoc, item, summary.path[i])
    end
    return item, odoc, summary.kind
  end

  local entries, seen_path = {}, {}
  local walk

  local function add(name, item, doc, fallback_kind, prefix, stack)
    local kind = item and next(item.inner) or fallback_kind
    if not (name and KINDS[kind]) then
      return
    end
    local path = prefix .. '::' .. name
    if not seen_path[path] then
      seen_path[path] = true
      entries[#entries + 1] = { path = path, name = name, kind = kind, docs = item and item.docs }
    end
    if item and item.inner.module then
      walk(doc, item, path, stack)
    end
  end

  function walk(doc, module, prefix, stack)
    if stack[module] then
      return -- re-export cycle
    end
    stack[module] = true
    for _, id in ipairs(module.inner.module.items) do
      local item = doc.index[tostring(id)]
      if item and item.visibility == 'public' then
        local use = item.inner.use
        if not use then
          add(item.name, item, doc, nil, prefix, stack)
        elseif use.id then
          local target, tdoc, kind = resolve(doc, use.id)
          if not use.is_glob then
            add(use.name, target, tdoc, kind, prefix, stack)
          elseif target and target.inner.module then
            walk(tdoc, target, prefix, stack)
          end
        end
      end
    end
    stack[module] = nil
  end

  for _, crate in ipairs(crates) do
    local doc = load(crate)
    if doc then
      local root = doc.index[tostring(doc.root)]
      walk(doc, root, root.name, {})
    end
  end
  table.sort(entries, function(a, b) return a.path < b.path end)
  return entries
end

--- Expands a use tree like `nom::{a::b, c::{self, d}, e::*}` into the set
--- `out` of full paths (`nom::a::b`, `nom::c`, `nom::c::d`, `nom::e::*`).
function M.use_paths(prefix, tree, out)
  tree = vim.trim(tree)
  local head, body = tree:match '^([^{]*){(.*)}$'
  if not head then
    local path = tree:gsub('%s+as%s+.*$', '')
    out[path == 'self' and prefix:gsub('::$', '') or prefix .. path] = true
    return
  end
  local depth, start = 0, 1
  for pos = 1, #body + 1 do
    local c = body:sub(pos, pos)
    if c == '{' then
      depth = depth + 1
    elseif c == '}' then
      depth = depth - 1
    elseif (c == ',' or c == '') and depth == 0 then
      if body:sub(start, pos - 1):find '%S' then
        M.use_paths(prefix .. head, body:sub(start, pos - 1), out)
      end
      start = pos + 1
    end
  end
end

--- Inserts `name` at (row, col) and adds `use <path>;` unless already there.
function M.insert(buf, row, col, entry)
  vim.api.nvim_buf_set_text(buf, row - 1, col, row - 1, col, { entry.name })
  vim.api.nvim_win_set_cursor(0, { row, col + #entry.name })

  -- ponytail: always a separate `use` line after the last top-level `use`;
  -- run rust-analyzer's "Merge imports" assist if you want it grouped.
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local imported, at, i = {}, 0, 1
  while i <= #lines do
    local line = lines[i]
    if line:match '^use ' or line:match '^pub use ' then
      local stmt = line
      while not stmt:find(';', 1, true) and lines[i + 1] do
        i = i + 1 -- multi-line `use a::{ ... };`
        stmt = stmt .. lines[i]
      end
      M.use_paths('', stmt:gsub('^pub ', ''):gsub('^use ', ''):gsub(';.*$', ''), imported)
      at = i
    elseif at == 0 and (line:match '^#!%[' or line:match '^//!' or line:match '^extern crate ') then
      at = i
    end
    i = i + 1
  end
  if imported[entry.path] or imported[entry.path:gsub('[^:]+$', '*')] then
    return
  end
  vim.api.nvim_buf_set_lines(buf, at, at, false, { ('use %s;'):format(entry.path) })
end

local cache = {} -- project root -> { stamp, entries, doc_ran }

--- Calls `cb(entries)` with the index for the current buffer's project,
--- running `cargo doc` first if the JSON is missing or older than Cargo.lock.
local function with_index(force, cb)
  local root = vim.fs.root(0, 'Cargo.toml')
  if not root then
    return vim.notify('rust-import: no Cargo.toml found', vim.log.levels.ERROR)
  end
  local meta = vim.system({ 'cargo', 'metadata', '--no-deps', '--format-version', '1' }, { cwd = root, text = true }):wait()
  if meta.code ~= 0 then
    return vim.notify('rust-import: cargo metadata failed\n' .. meta.stderr, vim.log.levels.ERROR)
  end
  meta = vim.json.decode(meta.stdout)
  local doc_dir = meta.target_directory .. '/doc'
  local crates, seen = {}, {}
  for _, package in ipairs(meta.packages) do
    for _, dep in ipairs(package.dependencies) do
      -- ponytail: assumes lib name == package name with `-` -> `_`; renamed
      -- libs and `package = ".."` renames are skipped (no JSON file found).
      local crate = dep.name:gsub('-', '_')
      if not seen[crate] then
        seen[crate] = true
        crates[#crates + 1] = crate
      end
    end
  end

  local stamp = mtime(meta.workspace_root .. '/Cargo.lock') or 0
  local cached = cache[root]
  if not cached or cached.stamp ~= stamp then
    cached = { stamp = stamp }
    cache[root] = cached
  end
  if cached.entries and not force then
    return cb(cached.entries)
  end

  local function finish()
    cached.entries = M.build(doc_dir, crates)
    cb(cached.entries)
  end

  local stale = force
  for _, crate in ipairs(crates) do
    local t = mtime(('%s/%s.json'):format(doc_dir, crate))
    stale = stale or (not cached.doc_ran and (not t or t < stamp))
  end
  if not stale then
    return finish()
  end

  vim.notify 'rust-import: generating rustdoc JSON (cargo doc)...'
  cached.doc_ran = true
  -- ponytail: documents all transitive deps too (~15 s cold); restrict with
  -- `-p` per direct dep if that ever gets slow.
  vim.system({ 'cargo', 'doc', '--quiet' }, {
    cwd = root,
    text = true,
    env = { RUSTDOCFLAGS = '-Z unstable-options --output-format json' },
  }, function(result)
    vim.schedule(function()
      if result.code ~= 0 then
        vim.notify('rust-import: cargo doc failed (needs nightly)\n' .. result.stderr, vim.log.levels.ERROR)
      end
      finish()
    end)
  end)
end

--- Opens the picker. `opts.force` regenerates the rustdoc JSON first.
function M.pick(opts)
  opts = opts or {}
  local buf = vim.api.nvim_get_current_buf()
  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  local insert_mode = vim.fn.mode():sub(1, 1) == 'i'

  with_index(opts.force, function(entries)
    local actions = require 'telescope.actions'
    local action_state = require 'telescope.actions.state'
    require('telescope.pickers')
      .new({}, {
        prompt_title = 'Rust import',
        finder = require('telescope.finders').new_table {
          results = entries,
          entry_maker = function(entry)
            return { value = entry, ordinal = entry.path, display = ('%-10s %s'):format(entry.kind, entry.path) }
          end,
        },
        sorter = require('telescope.config').values.generic_sorter {},
        previewer = require('telescope.previewers').new_buffer_previewer {
          title = 'Docs',
          define_preview = function(self, selected)
            local entry = selected.value
            local text = ('`%s %s`\n\n%s'):format(entry.kind, entry.path, entry.docs or '_no docs_')
            vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, vim.split(text, '\n'))
            vim.bo[self.state.bufnr].filetype = 'markdown'
            vim.wo[self.state.winid].wrap = true
          end,
        },
        attach_mappings = function(prompt_bufnr)
          actions.select_default:replace(function()
            local selected = action_state.get_selected_entry()
            actions.close(prompt_bufnr)
            if not selected then
              return
            end
            M.insert(buf, row, col, selected.value)
            if insert_mode then
              vim.schedule(function()
                -- back onto the name's last character, then append after it
                local r = vim.api.nvim_win_get_cursor(0)[1]
                vim.api.nvim_win_set_cursor(0, { r, col + #selected.value.name - 1 })
                vim.api.nvim_feedkeys('a', 'n', false)
              end)
            end
          end)
          return true
        end,
      })
      :find()
  end)
end

return M
