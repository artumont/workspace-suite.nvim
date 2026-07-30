---@module workspace-suite
--- workspace-suite.nvim — VS Code-style workspace management for Neovim
---
--- Features:
---   • Create `.code-workspace` files interactively or from open tabs
---   • Open workspace files with a Telescope picker to choose folders
---   • Auto-save / auto-load buffer sessions per workspace root

local utils = require("workspace-suite.utils")
local session = require("workspace-suite.session")

local M = {}

---@class WorkspaceSuiteConfig
---@field keys WorkspaceSuiteKeys
---@field session WorkspaceSuiteSession
---@field open_tab_callback? fun(entry: {label: string, root: string}) Called after each tab is created during workspace open. Override to set up your own tree/sidebar.

---@class WorkspaceSuiteKeys
---@field toggle_select string Keymap in the picker to toggle multi-select (default "<Tab>")
---@field confirm string Keymap to confirm / open selected (default "<CR>")
---@field select_all string Keymap to select all and open (default "<C-a>")

---@class WorkspaceSuiteSession
---@field auto_save boolean Auto-save session on VimLeavePre (default true)
---@field auto_load boolean Auto-load session on VimEnter when workspace file exists (default true)

---@type WorkspaceSuiteConfig
M.config = {
  keys = {
    toggle_select = "<Tab>",
    confirm = "<CR>",
    select_all = "<C-a>",
  },
  session = {
    auto_save = true,
    auto_load = false,
  },
  open_tab_callback = nil,
}

-- ────────────────────────────────────────────────────────────────
-- Setup
-- ────────────────────────────────────────────────────────────────

--- Initialise the plugin.
---@param opts? table Partial config overrides
function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})

  -- Register user commands
  vim.api.nvim_create_user_command("WorkspaceCreate", function()
    M.create_workspace()
  end, { desc = "Create a .code-workspace file from open tabs or interactively" })

  vim.api.nvim_create_user_command("WorkspaceOpen", function()
    M.open_workspace()
  end, { desc = "Open a .code-workspace file and pick folders" })

  vim.api.nvim_create_user_command("WorkspaceEdit", function()
    M.edit_workspace()
  end, { desc = "Edit the current workspace file — add/remove folders" })

  vim.api.nvim_create_user_command("WorkspaceSessionSave", function()
    M.save_session()
  end, { desc = "Save the current buffer session" })

  vim.api.nvim_create_user_command("WorkspaceSessionLoad", function()
    M.load_session()
  end, { desc = "Load a saved buffer session" })

  vim.api.nvim_create_user_command("WorkspaceSessionDelete", function()
    M.delete_session()
  end, { desc = "Delete the saved session for this workspace" })

  -- Autocmds for auto-save / auto-load
  local augroup = vim.api.nvim_create_augroup("WorkspaceSuite", { clear = true })

  if M.config.session.auto_save then
    vim.api.nvim_create_autocmd("VimLeavePre", {
      group = augroup,
      callback = function()
        local ws_file = utils.find_active_workspace()
        if ws_file then
          session.save(ws_file)
        end
      end,
    })
  end

  if M.config.session.auto_load then
    vim.api.nvim_create_autocmd("VimEnter", {
      group = augroup,
      nested = true,
      callback = function()
        -- Only auto-load when Neovim was opened without file arguments
        if vim.fn.argc() > 0 then
          return
        end
        local ws_file = utils.find_active_workspace()
        if ws_file then
          -- Defer so the UI is fully initialised
          vim.defer_fn(function()
            session.load(ws_file)
          end, 50)
        end
      end,
    })
  end
end

-- ────────────────────────────────────────────────────────────────
-- Session API
-- ────────────────────────────────────────────────────────────────

--- Save the current buffer session.
---@param workspace_file? string Optional path to .code-workspace file
---@return boolean ok
function M.save_session(workspace_file)
  workspace_file = workspace_file or utils.find_active_workspace()
  if not workspace_file then
    return false
  end
  local ok = session.save(workspace_file)
  if ok then
    vim.notify("[workspace-suite] session saved", vim.log.levels.INFO)
  end
  return ok
end

--- Load the saved buffer session.
---@param workspace_file? string Optional path to .code-workspace file
---@return boolean ok
function M.load_session(workspace_file)
  workspace_file = workspace_file or utils.find_active_workspace()
  if not workspace_file then
    vim.notify("[workspace-suite] no active workspace found", vim.log.levels.WARN)
    return false
  end
  local ok = session.load(workspace_file)
  return ok
end

--- Delete the saved buffer session.
---@param workspace_file? string Optional path to .code-workspace file
function M.delete_session(workspace_file)
  workspace_file = workspace_file or utils.find_active_workspace()
  if not workspace_file then
    vim.notify("[workspace-suite] no active workspace found", vim.log.levels.WARN)
    return
  end
  session.delete(workspace_file)
  vim.notify("[workspace-suite] session deleted", vim.log.levels.INFO)
end

-- ────────────────────────────────────────────────────────────────
-- Create workspace
-- ────────────────────────────────────────────────────────────────

--- Gather folder information from currently open tabs.
--- Each tab's working directory (`tcd`) is treated as a workspace folder.
---@return table[] entries List of {label, root} tables
local function tabs_to_entries()
  local entries = {}
  local seen = {}

  for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
    -- Get the tab-local directory (tcd). If no tcd was set, falls back to global cwd.
    local tab_cwd = vim.fn.getcwd(-1, vim.api.nvim_tabpage_get_number(tab))
    tab_cwd = vim.fn.fnamemodify(tab_cwd, ":p"):gsub("/$", "")

    if not seen[tab_cwd] then
      seen[tab_cwd] = true
      table.insert(entries, {
        label = vim.fn.fnamemodify(tab_cwd, ":t"),
        root = tab_cwd,
      })
    end
  end

  return entries
end

--- Create a `.code-workspace` file.
--- Offers to import from currently open tabs or add folders interactively.
function M.create_workspace()
  M._show_creation_method_picker(utils.find_root())
end

--- Create workspace from open tabs.
---@param root string Project root
function M._create_from_tabs(root)
  local entries = tabs_to_entries()

  if #entries == 0 then
    vim.notify("[workspace-suite] no tabs with distinct directories found", vim.log.levels.WARN)
    return
  end

  -- Build the workspace data
  local folders = {}
  for _, e in ipairs(entries) do
    table.insert(folders, {
      name = e.label,
      path = utils.make_relative(root, e.root),
    })
  end

  -- Ask for filename
  vim.ui.input({
    prompt = "Workspace filename (relative to " .. root .. "): ",
    default = vim.fn.fnamemodify(root, ":t") .. ".code-workspace",
  }, function(name)
    if not name or name == "" then
      return
    end

    -- Ensure extension
    if not name:match("%.code%-workspace$") then
      name = name .. ".code-workspace"
    end

    local filepath = root .. "/" .. name
    local data = { folders = folders, settings = {} }
    local ok, err = utils.write_json(filepath, data)
    if ok then
      vim.notify("[workspace-suite] created " .. filepath, vim.log.levels.INFO)
    else
      vim.notify("[workspace-suite] " .. (err or "write failed"), vim.log.levels.ERROR)
    end
  end)
end

-- ────────────────────────────────────────────────────────────────
-- Interactive folder picker (multi-select)
-- ────────────────────────────────────────────────────────────────

---@class PickerItem
---@field type "dir"|"up"|"manual"|"confirm"|"sep"
---@field name? string
---@field path? string
---@field checked? boolean
---@field display? string

---@class PickerState
---@field root string
---@field cwd string
---@field selected table<string, {name:string, path:string}>
---@field mode "create"|"edit"
---@field workspace_file? string
---@field on_confirm fun(selected: table[])
---@field items PickerItem[]
---@field item_lines integer[] Buffer row for each item
---@field cursor integer
---@field win integer|nil
---@field buf integer|nil

--- Active picker state (nil when no picker open)
local picker_state = nil ---@type PickerState|nil
local picker_namespace = vim.api.nvim_create_namespace("workspace-suite-folder-picker")
local picker_redraw

--- Close the interactive picker.
local function picker_close()
  local ps = picker_state
  if not ps then return end
  picker_state = nil
  if ps.win and vim.api.nvim_win_is_valid(ps.win) then
    vim.api.nvim_win_close(ps.win, true)
  end
  if ps.buf and vim.api.nvim_buf_is_valid(ps.buf) then
    vim.api.nvim_buf_delete(ps.buf, { force = true })
  end
end

--- Move cursor by delta, skipping visual separators.
---@param delta integer
local function picker_move(delta)
  local ps = picker_state
  if not ps then return end

  local cursor = ps.cursor
  while true do
    local next_cursor = math.max(1, math.min(#ps.items, cursor + delta))
    if next_cursor == cursor or ps.items[next_cursor].type ~= "sep" then
      ps.cursor = next_cursor
      break
    end
    cursor = next_cursor
  end

  local row = ps.item_lines[ps.cursor]
  if row then
    pcall(vim.api.nvim_win_set_cursor, ps.win, { row, 2 })
  end
end

--- Toggle selection on current directory item.
local function picker_toggle()
  local ps = picker_state
  if not ps then return end
  local item = ps.items[ps.cursor]
  if not item or item.type ~= "dir" then return end

  if ps.selected[item.path] then
    ps.selected[item.path] = nil
    item.checked = false
  else
    ps.selected[item.path] = { name = item.name, path = item.path }
    item.checked = true
  end

  picker_redraw()
end

--- Activate current item (Enter key).
local function picker_activate()
  local ps = picker_state
  if not ps then return end
  local item = ps.items[ps.cursor]
  if not item then return end

  if item.type == "dir" then
    -- Navigate into directory
    local abs = item.path
    if vim.fn.isdirectory(abs) == 1 then
      ps.cwd = abs
      ps.cursor = 1
      picker_redraw()
    end
  elseif item.type == "up" then
    ps.cwd = item.path
    ps.cursor = 1
    picker_redraw()
  elseif item.type == "manual" then
    -- Temporarily close picker, ask for path, reopen
    picker_close()
    vim.ui.input({
      prompt = "Enter path: ",
      completion = "dir",
    }, function(input)
      if input and input ~= "" then
        local abs = vim.fn.fnamemodify(input, ":p"):gsub("/$", "")
        if vim.fn.isdirectory(abs) ~= 1 then
          vim.notify("[workspace-suite] not a directory: " .. abs, vim.log.levels.WARN)
        else
          local name = vim.fn.fnamemodify(abs, ":t")
          ps.selected[abs] = { name = name, path = abs }
          vim.notify(("[workspace-suite] added: %s"):format(abs), vim.log.levels.INFO)
        end
      end
      -- Re-open (even on cancel, to show current state)
      picker_state = ps
      picker_redraw()
    end)
  elseif item.type == "confirm" then
    local selected_list = {}
    for _, v in pairs(ps.selected) do
      table.insert(selected_list, v)
    end
    table.sort(selected_list, function(a, b) return a.name < b.name end)
    picker_close()
    if ps.on_confirm then
      ps.on_confirm(selected_list)
    end
  end
end

--- Build item list for current cwd.
---@param cwd string
---@param selected table<string, {name:string, path:string}>
---@return PickerItem[]
local function picker_build_items(cwd, selected)
  local items = {} ---@type PickerItem[]

  -- Go-up entry
  local parent = vim.fn.fnamemodify(cwd, ":h")
  if parent ~= cwd then
    table.insert(items, { type = "up", display = ".. (up)", path = parent })
  end

  -- Read subdirectories
  local dirs = {}
  local ok, scan = pcall(vim.fn.readdir, cwd)
  if ok then
    dirs = scan
  else
    -- Fallback: libuv scandir (works on all Neovim versions)
    local handle = vim.loop.fs_scandir(cwd)
    if handle then
      while true do
        local name = vim.loop.fs_scandir_next(handle)
        if not name then break end
        table.insert(dirs, name)
      end
    end
  end

  table.sort(dirs)
  for _, name in ipairs(dirs) do
    local abs = cwd .. "/" .. name
    if not name:match("^%.") and vim.fn.isdirectory(abs) == 1 then
      table.insert(items, {
        type = "dir",
        name = name,
        path = abs,
        checked = selected[abs] ~= nil,
      })
    end
  end

  -- Separator + actions
  table.insert(items, { type = "sep" })
  table.insert(items, { type = "manual", display = "Enter path manually..." })

  local count = 0
  for _ in pairs(selected) do count = count + 1 end
  table.insert(items, {
    type = "confirm",
    display = "Confirm" .. (count > 0 and (" (" .. count .. " folder" .. (count > 1 and "s" or "") .. ")") or " (0 folders)"),
  })

  return items
end

--- Redraw the picker floating window using active colorscheme highlights.
picker_redraw = function()
  local ps = picker_state
  if not ps then return end

  ps.items = picker_build_items(ps.cwd, ps.selected)
  ps.cursor = math.min(ps.cursor, #ps.items)
  if ps.cursor < 1 then ps.cursor = 1 end

  local max_width = math.max(20, vim.o.columns - 4)
  local width = math.min(max_width, math.max(58, math.floor(vim.o.columns * 0.65)))
  local sep = string.rep("─", width - 2)
  local lines = {} ---@type string[]
  local highlights = {}
  ps.item_lines = {}

  local function append(text, group)
    table.insert(lines, text)
    if group then
      table.insert(highlights, { group = group, line = #lines - 1, start_col = 0, end_col = -1 })
    end
    return #lines
  end

  local heading = ps.mode == "edit" and "Manage workspace folders" or "Select workspace folders"
  append("  " .. heading, "FloatTitle")
  append("  " .. ps.cwd, "Comment")
  append(sep, "FloatBorder")

  for i, item in ipairs(ps.items) do
    if item.type == "sep" then
      ps.item_lines[i] = append(sep, "FloatBorder")
    elseif item.type == "up" then
      ps.item_lines[i] = append("  ..  Parent directory", "Directory")
    elseif item.type == "dir" then
      local mark = item.checked and "x" or " "
      local line = "  [" .. mark .. "] " .. item.name
      ps.item_lines[i] = append(line)
      local group = item.checked and "String" or "Directory"
      table.insert(highlights, { group = group, line = #lines - 1, start_col = 2, end_col = -1 })
    elseif item.type == "manual" then
      append("")
      ps.item_lines[i] = append("  +  Add folder by path", "Special")
    elseif item.type == "confirm" then
      ps.item_lines[i] = append("  >  " .. item.display, "Function")
    end
  end

  append(sep, "FloatBorder")
  append("  Tab toggle selection   Enter open / continue   Esc cancel", "Comment")

  local max_height = math.max(8, vim.o.lines - 4)
  local height = math.min(math.max(#lines, 9), max_height)
  local row = math.floor((vim.o.lines - height) / 2)
  local col = math.floor((vim.o.columns - width) / 2)

  vim.bo[ps.buf].modifiable = true
  vim.bo[ps.buf].buftype = "nofile"
  vim.bo[ps.buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(ps.buf, 0, -1, false, lines)
  vim.api.nvim_buf_clear_namespace(ps.buf, picker_namespace, 0, -1)
  for _, highlight in ipairs(highlights) do
    vim.api.nvim_buf_add_highlight(
      ps.buf, picker_namespace, highlight.group, highlight.line, highlight.start_col, highlight.end_col
    )
  end
  vim.bo[ps.buf].modifiable = false

  if ps.win and vim.api.nvim_win_is_valid(ps.win) then
    vim.api.nvim_win_set_config(ps.win, {
      relative = "editor",
      width = width,
      height = height,
      row = row,
      col = col,
    })
  else
    ps.win = vim.api.nvim_open_win(ps.buf, true, {
      relative = "editor",
      width = width,
      height = height,
      row = row,
      col = col,
      style = "minimal",
      border = "rounded",
      title = ps.mode == "edit" and " Edit Workspace " or " Add Folders ",
      title_pos = "center",
    })
  end

  -- Standard highlight groups inherit active colorscheme colors.
  vim.wo[ps.win].cursorline = true
  vim.wo[ps.win].cursorlineopt = "line"
  vim.wo[ps.win].winhighlight = "Normal:NormalFloat,NormalNC:NormalFloat,EndOfBuffer:NormalFloat,CursorLine:Visual"
  vim.wo[ps.win].number = false
  vim.wo[ps.win].relativenumber = false
  vim.wo[ps.win].signcolumn = "no"
  vim.wo[ps.win].wrap = false

  local cursor_row = ps.item_lines[ps.cursor]
  if cursor_row then
    pcall(vim.api.nvim_win_set_cursor, ps.win, { cursor_row, 2 })
  end
end

--- Open the interactive folder picker.
---@param opts {root:string, selected?:table, mode?:"create"|"edit", workspace_file?:string, on_confirm:fun(selected:table[])}
function M._show_folder_picker(opts)
  -- Close any existing picker
  picker_close()

  local ps = {} ---@type PickerState
  ps.root = opts.root
  ps.cwd = opts.root
  ps.selected = opts.selected or {}
  ps.mode = opts.mode or "create"
  ps.workspace_file = opts.workspace_file
  ps.on_confirm = opts.on_confirm
  ps.items = {}
  ps.cursor = 1

  -- Create the buffer
  ps.buf = vim.api.nvim_create_buf(false, true)

  -- Set up keymaps once
  local function buf_map(mode, lhs, cb)
    pcall(vim.api.nvim_buf_set_keymap, ps.buf, mode, lhs, "", {
      noremap = true, silent = true, callback = cb,
    })
  end

  buf_map("n", "j", function() picker_move(1) end)
  buf_map("n", "k", function() picker_move(-1) end)
  buf_map("n", "<Down>", function() picker_move(1) end)
  buf_map("n", "<Up>", function() picker_move(-1) end)
  buf_map("n", "<Tab>", picker_toggle)
  buf_map("n", "<S-Tab>", function() picker_move(-1) end)
  buf_map("n", "<CR>", picker_activate)
  buf_map("n", "<Esc>", picker_close)
  buf_map("n", "q", picker_close)

  picker_state = ps
  picker_redraw()
end

--- Show workspace creation methods in a float matching the folder picker.
---@param root string Project root
function M._show_creation_method_picker(root)
  local choices = {
    { label = "Import folders from open tabs", action = M._create_from_tabs },
    { label = "Browse folders manually", action = M._create_manually },
  }
  local cursor = 1
  local buf = vim.api.nvim_create_buf(false, true)
  local win = nil
  local namespace = vim.api.nvim_create_namespace("workspace-suite-creation-picker")

  local function close()
    if win and vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
  end

  local function set_cursor()
    if win and vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_set_cursor(win, { cursor + 3, 2 })
    end
  end

  local function move(delta)
    cursor = math.max(1, math.min(#choices, cursor + delta))
    set_cursor()
  end

  local function choose()
    local choice = choices[cursor]
    close()
    choice.action(root)
  end

  local function map(lhs, callback)
    vim.keymap.set("n", lhs, callback, { buffer = buf, silent = true, nowait = true })
  end

  map("j", function() move(1) end)
  map("k", function() move(-1) end)
  map("<Down>", function() move(1) end)
  map("<Up>", function() move(-1) end)
  map("<CR>", choose)
  map("<Esc>", close)
  map("q", close)

  local max_width = math.max(20, vim.o.columns - 4)
  local width = math.min(max_width, math.max(58, math.floor(vim.o.columns * 0.65)))
  local sep = string.rep("─", width - 2)
  local lines = {
    "  Create workspace",
    "  " .. root,
    sep,
    "  Import folders from open tabs",
    "  Browse folders manually",
    sep,
    "  Enter choose   Esc cancel",
  }
  local height = #lines
  local row = math.floor((vim.o.lines - height) / 2)
  local col = math.floor((vim.o.columns - width) / 2)

  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.api.nvim_buf_add_highlight(buf, namespace, "FloatTitle", 0, 0, -1)
  vim.api.nvim_buf_add_highlight(buf, namespace, "Comment", 1, 0, -1)
  vim.api.nvim_buf_add_highlight(buf, namespace, "FloatBorder", 2, 0, -1)
  vim.api.nvim_buf_add_highlight(buf, namespace, "Special", 3, 2, -1)
  vim.api.nvim_buf_add_highlight(buf, namespace, "Directory", 4, 2, -1)
  vim.api.nvim_buf_add_highlight(buf, namespace, "FloatBorder", 5, 0, -1)
  vim.api.nvim_buf_add_highlight(buf, namespace, "Comment", 6, 0, -1)
  vim.bo[buf].modifiable = false

  win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = row,
    col = col,
    style = "minimal",
    border = "rounded",
    title = " Create Workspace ",
    title_pos = "center",
  })
  vim.wo[win].cursorline = true
  vim.wo[win].cursorlineopt = "line"
  vim.wo[win].winhighlight = "Normal:NormalFloat,NormalNC:NormalFloat,EndOfBuffer:NormalFloat,CursorLine:Visual"
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].wrap = false
  set_cursor()
end

--- Create workspace by manually picking folders.
---@param root string Project root
function M._create_manually(root)
  M._show_folder_picker({
    root = root,
    selected = {},
    mode = "create",
    on_confirm = function(selected_list)
      if #selected_list == 0 then
        vim.notify("[workspace-suite] no folders selected, aborting", vim.log.levels.WARN)
        return
      end
      local folders = {}
      for _, sel in ipairs(selected_list) do
        table.insert(folders, {
          name = sel.name,
          path = utils.make_relative(root, sel.path),
        })
      end
      M._finish_workspace_create(root, folders)
    end,
  })
end

--- Finish workspace creation by asking for a filename.
---@param root string
---@param folders table[]
function M._finish_workspace_create(root, folders)
  vim.ui.input({
    prompt = "Workspace filename (relative to " .. root .. "): ",
    default = vim.fn.fnamemodify(root, ":t") .. ".code-workspace",
  }, function(name)
    if not name or name == "" then
      return
    end
    if not name:match("%.code%-workspace$") then
      name = name .. ".code-workspace"
    end
    local filepath = root .. "/" .. name
    local data = { folders = folders, settings = {} }
    local ok, err = utils.write_json(filepath, data)
    if ok then
      vim.notify("[workspace-suite] created " .. filepath, vim.log.levels.INFO)
    else
      vim.notify("[workspace-suite] " .. (err or "write failed"), vim.log.levels.ERROR)
    end
  end)
end

-- ────────────────────────────────────────────────────────────────
-- Open workspace
-- ────────────────────────────────────────────────────────────────

--- Parse a workspace file and return the list of valid folder entries.
---@param workspace_file string Absolute path to .code-workspace file
---@return table[]|nil entries List of {label, root}
local function parse_workspace(workspace_file)
  local data, err = utils.read_json(workspace_file)
  if not data then
    vim.notify("[workspace-suite] " .. (err or "read failed"), vim.log.levels.ERROR)
    return nil
  end

  if not data.folders then
    vim.notify("[workspace-suite] workspace has no 'folders' key", vim.log.levels.ERROR)
    return nil
  end

  local workspace_dir = vim.fn.fnamemodify(workspace_file, ":p:h")
  local entries = {}

  for _, folder in ipairs(data.folders) do
    local abs = vim.fn.fnamemodify(workspace_dir .. "/" .. folder.path, ":p"):gsub("/$", "")
    if vim.fn.isdirectory(abs) == 1 then
      table.insert(entries, {
        label = folder.name or vim.fn.fnamemodify(abs, ":t"),
        root = abs,
      })
    end
  end

  if #entries == 0 then
    vim.notify("[workspace-suite] no valid folders in workspace", vim.log.levels.WARN)
    return nil
  end

  return entries
end

--- Open selected folder entries as tabs.
---@param selected table[] List of {label, root}
local function open_tabs(selected)
  local callback = M.config.open_tab_callback

  local function open_next(i)
    if i > #selected then
      vim.cmd("tablast")
      return
    end

    local entry = selected[i]
    vim.cmd("tabnew")
    vim.cmd("tcd " .. vim.fn.fnameescape(entry.root))

    -- Create a scratch buffer so the tab isn't empty
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, entry.label .. " [" .. i .. "]")
    vim.api.nvim_win_set_buf(0, buf)
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "wipe"

    if callback then
      callback(entry)
    end

    vim.defer_fn(function()
      open_next(i + 1)
    end, 100)
  end

  open_next(1)
end

--- Show a Telescope picker for workspace folder entries.
---@param entries table[] List of {label, root}
---@param title string Picker title
local function pick_folders(entries, title)
  local has_telescope, _ = pcall(require, "telescope")
  if not has_telescope then
    -- Fallback: vim.ui.select
    M._pick_folders_fallback(entries, title)
    return
  end

  local pickers = require("telescope.pickers")
  local finders = require("telescope.finders")
  local conf = require("telescope.config").values
  local actions = require("telescope.actions")
  local action_state = require("telescope.actions.state")
  local entry_display = require("telescope.pickers.entry_display")

  local displayer = entry_display.create({
    separator = " ",
    items = {
      { width = 24 },
      { remaining = true },
    },
  })

  local keys = M.config.keys

  pickers
    .new({}, {
      prompt_title = title,
      finder = finders.new_table({
        results = entries,
        entry_maker = function(entry)
          return {
            value = entry,
            display = function()
              return displayer({
                { entry.label, "TelescopeResultsIdentifier" },
                { entry.root, "TelescopeResultsComment" },
              })
            end,
            ordinal = entry.label,
          }
        end,
      }),
      sorter = conf.generic_sorter({}),
      attach_mappings = function(prompt_bufnr, map)
        -- Default confirm: open multi-selected, or single selected
        actions.select_default:replace(function()
          local picker = action_state.get_current_picker(prompt_bufnr)
          local selected = picker:get_multi_selection()
          if #selected == 0 then
            selected = { action_state.get_selected_entry() }
          end
          actions.close(prompt_bufnr)
          open_tabs(vim.tbl_map(function(e)
            return e.value
          end, selected))
        end)

        -- Select all and open
        map({ "i", "n" }, keys.select_all, function()
          actions.close(prompt_bufnr)
          open_tabs(entries)
        end)

        return true
      end,
    })
    :find()
end

--- Fallback folder picker using vim.ui.select when Telescope is not available.
---@param entries table[]
---@param title string
function M._pick_folders_fallback(entries, title)
  local labels = {}
  for _, e in ipairs(entries) do
    table.insert(labels, e.label .. "  (" .. e.root .. ")")
  end

  -- Add an "Open all" option at the top
  table.insert(labels, 1, "[ Open ALL folders ]")

  vim.ui.select(labels, { prompt = title }, function(_, idx)
    if not idx then
      return
    end

    if idx == 1 then
      -- Open all
      open_tabs(entries)
    else
      open_tabs({ entries[idx - 1] })
    end
  end)
end

--- Show a Telescope picker to choose a workspace file from a list.
---@param files string[] List of workspace file paths
---@param callback fun(file: string) Called with the chosen file
local function pick_workspace_file(files, callback)
  local has_telescope, _ = pcall(require, "telescope")
  if not has_telescope then
    local labels = {}
    for _, f in ipairs(files) do
      table.insert(labels, vim.fn.fnamemodify(f, ":~:."))
    end
    vim.ui.select(labels, { prompt = "Select workspace file" }, function(_, idx)
      if idx then
        callback(files[idx])
      end
    end)
    return
  end

  local pickers = require("telescope.pickers")
  local finders = require("telescope.finders")
  local conf = require("telescope.config").values
  local actions = require("telescope.actions")
  local action_state = require("telescope.actions.state")

  pickers
    .new({}, {
      prompt_title = "Select Workspace File",
      finder = finders.new_table({
        results = files,
        entry_maker = function(entry)
          return {
            value = entry,
            display = vim.fn.fnamemodify(entry, ":~:."),
            ordinal = entry,
          }
        end,
      }),
      sorter = conf.generic_sorter({}),
      attach_mappings = function(prompt_bufnr, _)
        actions.select_default:replace(function()
          local selection = action_state.get_selected_entry()
          actions.close(prompt_bufnr)
          if selection then
            callback(selection.value)
          end
        end)
        return true
      end,
    })
    :find()
end

-- ────────────────────────────────────────────────────────────────
-- Edit workspace
-- ────────────────────────────────────────────────────────────────

--- Edit the current workspace: open the interactive picker with existing
--- folders pre-selected, then save changes back to the workspace file.
function M.edit_workspace()
  local ws_file = utils.find_active_workspace()
  if not ws_file then
    vim.notify("[workspace-suite] no active workspace file found", vim.log.levels.WARN)
    return
  end

  local data, err = utils.read_json(ws_file)
  if not data then
    vim.notify("[workspace-suite] " .. (err or "read failed"), vim.log.levels.ERROR)
    return
  end

  local ws_dir = vim.fn.fnamemodify(ws_file, ":p:h")
  local selected = {}

  for _, folder in ipairs(data.folders or {}) do
    local abs = vim.fn.fnamemodify(ws_dir .. "/" .. folder.path, ":p"):gsub("/$", "")
    if vim.fn.isdirectory(abs) == 1 then
      selected[abs] = {
        name = folder.name or vim.fn.fnamemodify(abs, ":t"),
        path = abs,
      }
    end
  end

  M._show_folder_picker({
    root = ws_dir,
    selected = selected,
    mode = "edit",
    workspace_file = ws_file,
    on_confirm = function(selected_list)
      local folders = {}
      for _, sel in ipairs(selected_list) do
        table.insert(folders, {
          name = sel.name,
          path = utils.make_relative(ws_dir, sel.path),
        })
      end
      data.folders = folders
      local ok, werr = utils.write_json(ws_file, data)
      if ok then
        vim.notify("[workspace-suite] updated workspace: " .. ws_file, vim.log.levels.INFO)
      else
        vim.notify("[workspace-suite] " .. (werr or "write failed"), vim.log.levels.ERROR)
      end
    end,
  })
end

-- ────────────────────────────────────────────────────────────────
-- Open workspace
-- ────────────────────────────────────────────────────────────────

--- Open a workspace: discover workspace files, pick one (if multiple), then
--- pick folders to open as tabs.
---@param workspace_file? string Optional direct path to a workspace file
function M.open_workspace(workspace_file)
  if workspace_file then
    local entries = parse_workspace(workspace_file)
    if entries then
      local title = "Select Folders — " .. vim.fn.fnamemodify(workspace_file, ":t")
      pick_folders(entries, title)
    end
    return
  end

  local root = utils.find_root()
  local files = utils.find_workspace_files(root)

  if #files == 0 then
    vim.notify("[workspace-suite] no .code-workspace files found", vim.log.levels.WARN)
    return
  end

  local function load(ws_file)
    local entries = parse_workspace(ws_file)
    if entries then
      local title = "Select Folders — " .. vim.fn.fnamemodify(ws_file, ":t")
      pick_folders(entries, title)
    end
  end

  if #files == 1 then
    load(files[1])
  else
    pick_workspace_file(files, load)
  end
end

return M
