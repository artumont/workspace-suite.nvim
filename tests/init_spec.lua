local ws = require("workspace-suite")

describe("workspace-suite init", function()
  before_each(function()
    -- reset config
    ws.config = {
      keys = {
        toggle_select = "<Tab>",
        confirm = "<CR>",
        select_all = "<C-a>",
      },
      session = {
        auto_save = true,
        auto_load = true,
      },
      open_tab_callback = nil,
    }
  end)

  it("should merge setup options", function()
    ws.setup({
      keys = {
        confirm = "<leader>o",
      },
      session = {
        auto_save = false,
      }
    })

    assert.are.equal("<leader>o", ws.config.keys.confirm)
    assert.are.equal("<Tab>", ws.config.keys.toggle_select)
    assert.are.equal(false, ws.config.session.auto_save)
    assert.are.equal(true, ws.config.session.auto_load)
  end)

  it("should register user commands", function()
    ws.setup()
    local cmds = vim.api.nvim_get_commands({})
    assert.is_not_nil(cmds.WorkspaceCreate)
    assert.is_not_nil(cmds.WorkspaceOpen)
    assert.is_not_nil(cmds.WorkspaceEdit)
    assert.is_not_nil(cmds.WorkspaceSessionSave)
    assert.is_not_nil(cmds.WorkspaceSessionLoad)
    assert.is_not_nil(cmds.WorkspaceSessionDelete)
  end)

  it("should toggle folders in interactive picker", function()
    local root = vim.fn.tempname()
    vim.fn.mkdir(root .. "/folder", "p")

    ws._show_folder_picker({ root = root, on_confirm = function() end })
    local keys = vim.api.nvim_replace_termcodes("j<Tab>", true, false, true)
    vim.api.nvim_feedkeys(keys, "x", false)
    vim.wait(50)

    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    local selected = vim.tbl_contains(lines, "  [x] folder")
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "x", false)
    vim.wait(50)
    vim.fn.delete(root, "rf")

    assert.is_true(selected)
  end)

  it("should choose creation method from themed picker", function()
    local root = vim.fn.tempname()
    local original = ws._create_from_tabs
    local selected_root = nil
    ws._create_from_tabs = function(path) selected_root = path end

    ws._show_creation_method_picker(root)
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "x", false)
    vim.wait(50)
    ws._create_from_tabs = original

    assert.are.equal(root, selected_root)
  end)
end)
