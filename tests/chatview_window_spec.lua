-- A chat view (obelus.chatview) and the keys that size and move windows: a
-- child Neovim with a UI attached, real keys and a real mouse. An invented
-- backend ("talk"); no CLI, no network.
T.describe("chatview windows")

local repo = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

-- In the child. `n` question and answer turns; opts: below (a split under the
-- chat), float (the caller's window is a float), chat (keys.chat), before
-- (Lua run first), long (answers of ten lines: where a short window leaves the
-- history's view then depends on the last answer), stack (the chat is a split
-- under the plan, as on a narrow screen), open (more api.open_chat options).
local PREAMBLE = [==[
  local root, n, opts = ...
  vim.o.mouse, vim.o.swapfile = "a", false
  if opts.before then
    load(opts.before)()
  end
  require("obelus").setup({
    root = root,
    persist = { backend = "data", auto = false },
    transport = { cli = { permissions = { enabled = false } } },
    keys = { chat = opts.chat or {} },
  })
  local turns = {}
  for i = 1, n do
    turns[#turns + 1] = { author = "you", text = "invented question " .. i, turn_id = "q" .. i }
    local more = opts.long and "\n\n- one\n- two\n- three\n- four\n- five\n- six\n\nand a last line" or " with more words"
    turns[#turns + 1] = { author = "agent", text = "invented answer " .. i .. more }
  end
  sends, closed = {}, {}
  local api = require("obelus.api")
  api.register_backend({
    name = "talk",
    schemes = { "talk" },
    turn_events = true,
    match = function()
      return false
    end,
    store = {
      list = function()
        return {}
      end,
      create = function() end,
      update = function() end,
      delete = function() end,
      resolve = function() end,
      get_chat = function(id)
        return { id = id, turns = vim.deepcopy(turns) }
      end,
    },
    transport = {
      send = function(_, emit)
        sends[#sends + 1] = emit
        return function() end
      end,
    },
  })
  plan = vim.api.nvim_get_current_win()
  if opts.float then
    win = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true, {
      relative = "editor", row = 2, col = 5, width = 70, height = 20, border = "rounded",
    })
  else
    vim.cmd(opts.stack and "belowright split" or "rightbelow vsplit")
    win = vim.api.nvim_get_current_win()
    if opts.below then
      vim.cmd("belowright new")
      below = vim.api.nvim_get_current_win()
      vim.api.nvim_set_current_win(win)
    end
  end
  h = api.open_chat(vim.tbl_extend("force", {
    backend = "talk",
    id = "s1",
    win = win,
    title = "chat",
    on_close = function(_, reason)
      closed[#closed + 1] = reason
    end,
  }, opts.open or {}))
  function box()
    local b = h.bufs().input
    return b and vim.fn.bufwinid(b) or -1
  end
  function name(w)
    return w == plan and "plan" or w == below and "below" or w == h.win() and "chat" or w == box() and "box" or "other"
  end
  -- the windows of this tab, the box against the chat window, and the view
  function state()
    local function tree(t)
      if t[1] == "leaf" then
        return name(t[2])
      end
      return t[1] .. "(" .. table.concat(vim.tbl_map(tree, t[2]), ",") .. ")"
    end
    local s = { layout = tree(vim.fn.winlayout()), size = {}, cur = name(vim.api.nvim_get_current_win()), tabs = #vim.api.nvim_list_tabpages() }
    s.mode, s.valid, s.closed, s.floats = vim.api.nvim_get_mode().mode, h.valid(), #closed, 0
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local float = vim.api.nvim_win_get_config(w).relative ~= ""
      s.floats = s.floats + (float and 1 or 0)
      if name(w) ~= "box" then
        s.size[name(w)] = { vim.api.nvim_win_get_width(w), vim.api.nvim_win_get_height(w) }
      end
    end
    local w, b = h.win(), box()
    s.boxes = h.bufs().input and #vim.fn.win_findbuf(h.bufs().input) or 0
    if w and b ~= -1 then
      local wi, cfg = vim.fn.getwininfo(w)[1], vim.api.nvim_win_get_config(b)
      local text = vim.api.nvim_win_get_height(w) - wi.winbar
      s.box = { vim.api.nvim_win_get_width(b), vim.api.nvim_win_get_height(b) }
      s.fits = s.box[1] == math.max(vim.api.nvim_win_get_width(w) - 2, 16) and cfg.relative == "win" and cfg.win == w
      s.under = cfg.row and text - cfg.row - cfg.height - 2 -- rows of the chat window under the box
      s.bottom = vim.fn.line("w$", w) == vim.api.nvim_buf_line_count(h.bufs().history)
      s.top = wi.topline
      s.same_tab = vim.api.nvim_win_get_tabpage(b) == vim.api.nvim_win_get_tabpage(w)
      s.text = table.concat(vim.api.nvim_buf_get_lines(h.bufs().input, 0, -1, false), "\n")
    end
    return s
  end
  -- the screen cell (row, col, 1-based) where `text` starts, at or right of
  -- column `from` (ASCII text only)
  function find(text, from)
    for r = 1, vim.o.lines do
      for c = from or 1, vim.o.columns - #text + 1 do
        local i = 1
        while i <= #text and vim.fn.screenstring(r, c + i - 1) == text:sub(i, i) do
          i = i + 1
        end
        if i > #text then
          return { r, c }
        end
      end
    end
  end
]==]

-- fn(c): c.keys(k) types, c.state() waits for Neovim to be idle and reads
local function with_child(n, opts, fn)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local child = dofile(repo .. "/tests/ui/rpc.lua").spawn({
    cmd = { vim.v.progpath, "--embed", "-n", "-i", "NONE", "-u", "NONE", "--noplugin" },
    cwd = dir,
  })
  local ok, err = pcall(function()
    child:request("nvim_ui_attach", { 140, 45, { rgb = true, ext_linegrid = true } })
    child:lua(
      "dofile(...)('chatview_window_spec ui child') vim.opt.rtp:prepend((select(2, ...)))",
      repo .. "/tests/xdg_guard.lua",
      repo
    )
    child:lua(PREAMBLE, dir, n, opts or vim.empty_dict())
    local c = {
      lua = function(...)
        return child:lua(...)
      end,
    }
    function c.settle()
      -- every key is taken, its events ran and what they scheduled ran too
      child:lua("settled = false vim.schedule(function() vim.schedule(function() settled = true end) end)")
      T.ok(
        vim.wait(5000, function()
          return child:lua("return settled and vim.fn.getchar(1) == 0")
        end, 5),
        "the child did not settle"
      )
      vim.wait(40)
      child:lua("vim.cmd.redraw()")
      vim.wait(20)
    end
    function c.state()
      c.settle()
      return child:lua("return state()")
    end
    function c.keys(k)
      child:request("nvim_input", { k })
      return c.state()
    end
    function c.send(k) -- no wait
      child:request("nvim_input", { k })
    end
    function c.mouse(button, action, row, col)
      child:request("nvim_input_mouse", { button, action, "", 0, row, col })
    end
    -- the colours of a screen cell: { fg, bg } (nil: Normal's)
    function c.colours(cell)
      local id = child:lua("return vim.fn.screenattr(...)", cell[1], cell[2])
      child:lua("return 1") -- (the UI's attribute table is up to date)
      local a = (child.attrs[id] or {}).rgb or {}
      return { a.foreground, a.background }
    end
    function c.resize(cols, rows)
      child:request("nvim_ui_try_resize", { cols, rows })
    end
    function c.focus(where)
      child:lua("h.focus(...)", where)
      c.settle()
    end
    c.settle()
    fn(c)
  end)
  child:close()
  vim.fn.delete(dir, "rf")
  if not ok then
    error(err, 0)
  end
end

local function seated(s, what)
  T.ok(s.bottom, what .. ": the last line is not shown")
  T.eq(s.under, 0, what .. ": rows under the box")
end

-- 1. following the bottom ----------------------------------------------------

for _, sizes in ipairs({ { 4 }, { 4, 2 }, { 7, 6, 5, 3, 2 } }) do
  T.it("follow: 30 rows, " .. table.concat(sizes, ", ") .. ", 30 by keys is at the bottom again", function()
    with_child(8, { below = true, long = true }, function(c)
      c.focus("history")
      seated(c.keys("30<C-w>_"), "30 rows")
      for _ = 1, 2 do
        for _, rows in ipairs(sizes) do
          T.eq(c.keys(rows .. "<C-w>_").size.chat[2], rows)
        end
        seated(c.keys("30<C-w>_"), "30 rows again")
      end
      -- and it still follows a reply
      c.lua(
        "h.set_draft('and then?') h.send() sends[1]({ type = 'start' }) sends[1]({ type = 'delta', text = 'one\\n\\ntwo' })"
      )
      c.lua("require('obelus.chatview').refresh()")
      seated(c.state(), "a reply")
    end)
  end)
end

T.it("follow: Z from a 4-row chat, from the box and from the history, and back", function()
  for _, where in ipairs({ "input", "history" }) do
    with_child(8, { below = true, long = true }, function(c)
      c.focus("history")
      c.keys("4<C-w>_")
      c.focus(where)
      seated(c.keys("Z"), "Z from the " .. where)
      T.eq(c.keys("Z").size.chat[2], 4)
      seated(c.keys("Z"), "Z again from the " .. where)
    end)
  end
end)

T.it("follow: a view scrolled up keeps its place through resizes of every kind", function()
  with_child(8, { below = true, long = true }, function(c)
    c.focus("history")
    c.keys("30<C-w>_")
    local top = c.keys("gg").top
    T.eq(top, 1)
    for _, k in ipairs({ "4<C-w>_", "2<C-w>_", "30<C-w>_", "10<C-w><lt>", "10<C-w>>" }) do
      local s = c.keys(k)
      T.eq(s.top, 1, k)
    end
    c.resize(120, 30)
    c.state()
    c.resize(140, 45)
    T.eq(c.state().top, 1, "terminal")
    c.lua("require('obelus.chatview').refresh()")
    T.eq(c.state().top, 1, "a repaint")
    c.focus("input")
    seated(c.keys("<M-b>"), "pin")
    c.focus("history")
    c.keys("4<C-w>_")
    seated(c.keys("30<C-w>_"), "pinned, then resized")
  end)
end)

T.it("follow: growing the window does not move a view scrolled up by a few rows", function()
  with_child(8, { below = true, long = true }, function(c)
    c.focus("history")
    c.keys("20<C-w>_")
    local up = c.keys("3<C-y>H") -- (the cursor on the top line: growing keeps that line)
    T.ok(not up.bottom)
    local grown = c.keys("30<C-w>_")
    T.eq({ grown.top, grown.bottom }, { up.top, true }, "grown until the last line shows")
    c.lua("require('obelus.chatview').refresh()")
    T.eq(c.state().top, up.top)
    c.keys("20<C-w>_")
    c.lua("require('obelus.chatview').refresh()")
    T.ok(not c.state().bottom, "a resize turned following on")
  end)
end)

T.it("follow: a window grown until the whole chat shows follows the reply that streams", function()
  with_child(1, { below = true, long = true }, function(c)
    c.lua("h.set_draft('and then?') h.send() sends[1]({ type = 'start' })")
    c.focus("history")
    c.keys("10<C-w>_")
    T.ok(not c.keys("gg").bottom)
    T.ok(c.keys("36<C-w>_").bottom)
    c.lua("for i = 1, 30 do sends[1]({ type = 'delta', text = 'paragraph ' .. i .. '\\n\\n' }) end")
    c.lua("require('obelus.chatview').refresh()")
    seated(c.state(), "the reply")
  end)
end)

T.it("follow: a real scroll turns it off right after a resize and in one command with it", function()
  local function off(what, run)
    with_child(8, { below = true, long = true }, function(c)
      c.focus("history")
      c.keys("30<C-w>_")
      c.lua([[
        vim.keymap.set("n", "<F5>", function() vim.cmd("resize 20") vim.cmd("normal! 5\25") end)
        vim.keymap.set("n", "<F6>", function() vim.cmd("normal! 5\25") vim.cmd("resize 20") end)
        vim.keymap.set("n", "<F7>", function() vim.cmd("resize 34") vim.cmd("normal! 9\25") end)
      ]])
      run(c)
      c.settle()
      c.lua("require('obelus.chatview').refresh()")
      local s = c.state()
      T.ok(not s.bottom, what .. ": still at the bottom after a repaint")
    end)
  end
  off("<C-y> after a resize in one input", function(c)
    c.send("20<C-w>_5<C-y>")
  end)
  off("<C-u> before a resize in one input", function(c)
    c.send("<C-u>20<C-w>_")
  end)
  off("one map: resize, scroll", function(c)
    c.send("<F5>")
  end)
  off("one map: scroll, resize", function(c)
    c.send("<F6>")
  end)
  off("one map: grow, scroll", function(c)
    c.send("<F7>")
  end)
  off("the wheel, then the terminal", function(c)
    c.mouse("wheel", "up", 5, 100)
    c.resize(130, 40)
  end)
  off("the terminal, then the wheel", function(c)
    c.resize(130, 40)
    c.mouse("wheel", "up", 5, 100)
  end)
  for _, mode in ipairs({ "", "i" }) do
    for _, first in ipairs({ "wheel", "terminal" }) do
      off(first .. " first, while Neovim is busy, mode " .. mode, function(c)
        c.focus("input")
        c.keys(mode)
        c.lua("vim.defer_fn(function() vim.uv.sleep(300) end, 0)")
        if first == "wheel" then
          c.mouse("wheel", "up", 5, 100)
        end
        c.send("ab")
        c.resize(130, 40)
        if first ~= "wheel" then
          c.mouse("wheel", "up", 5, 100)
        end
      end)
    end
  end
end)

T.it("follow: a scroll key that moved nothing does not make a later resize a scroll", function()
  with_child(1, { below = true, long = true }, function(c) -- all of it shows
    c.focus("history")
    c.keys("30<C-w>_")
    T.eq(c.keys("<C-y><C-u><C-b>").top, 1)
    c.keys("12<C-w>_")
    seated(c.state(), "12 rows")
  end)
end)

T.it("follow: typing in the box of a 4-row chat, then growing it", function()
  with_child(8, { below = true, long = true }, function(c)
    c.focus("history")
    c.keys("4<C-w>_")
    c.focus("input")
    local s = c.keys("ihello<CR>there<CR>and<CR>more")
    T.eq({ s.mode, s.cur, s.text }, { "i", "box", "hello\nthere\nand\nmore" })
    s = c.keys("<C-\\><C-n>")
    c.lua("vim.api.nvim_win_set_height(win, 30)")
    s = c.state()
    seated(s, "grown")
    T.eq(s.box[2], 4)
  end)
end)

T.it("follow: text that streams slowly through resizes; a resize changes no window but its own", function()
  for _, up in ipairs({ false, true }) do
    with_child(8, { below = true, long = true }, function(c)
      c.focus("history")
      c.keys("30<C-w>_")
      c.lua([[
        h.set_draft("and then?") h.send()
        sends[1]({ type = "start" })
        local i, t = 0, vim.uv.new_timer()
        t:start(10, 10, vim.schedule_wrap(function()
          i = i + 1
          if i <= 60 then
            sends[1]({ type = "delta", text = "word" .. i .. (i % 4 == 0 and "\n\n" or " ") })
          elseif i == 61 then
            t:stop() t:close()
            sends[1]({ type = "done" })
            done = true
          end
        end))
      ]])
      if up then
        c.keys("gg")
      end
      for _, k in ipairs({ "4<C-w>_", "30<C-w>_", "2<C-w>_", "30<C-w>_" }) do
        T.eq(c.keys(k).size.chat[2], tonumber(k:match("^%d+")))
      end
      T.ok(vim.wait(5000, function()
        return c.lua("return done == true")
      end, 10))
      local s = c.state()
      if up then
        T.eq(s.top, 1)
      else
        seated(s, "after the stream")
      end
    end)
  end
end)

-- 2. <C-w>T ------------------------------------------------------------------

for _, how in ipairs({
  { "the history", "history", "<C-w>T" },
  { "the box", "input", "<C-w>T" },
  { "the box, typed :wincmd T", "input", ":wincmd T<CR>" },
  { "the history, typed :wincmd T", "history", ":wincmd T<CR>" },
}) do
  T.it("T from " .. how[1] .. ": one live view with its box and draft in the new tab", function()
    with_child(30, nil, function(c)
      c.focus("input")
      c.keys("ia draft<C-\\><C-n>")
      c.focus(how[2])
      local s = c.keys(how[3])
      T.eq({ s.tabs, s.layout, s.valid, s.closed }, { 2, "chat", true, 0 })
      T.eq({ s.floats, s.boxes, s.same_tab, s.fits, s.text }, { 1, 1, true, true, "a draft" })
      T.eq(s.cur, how[2] == "input" and "box" or "chat")
      seated(s, "moved")
      -- it is the same live view: resizes, a reply and closing the window work
      c.resize(120, 30)
      s = c.state()
      T.ok(s.fits)
      seated(s, "terminal")
      c.lua("h.send() sends[1]({ type = 'start' }) sends[1]({ type = 'delta', text = 'moved and answered' })")
      c.lua("require('obelus.chatview').refresh()") -- the progress tick
      T.contains(
        c.lua("return table.concat(vim.api.nvim_buf_get_lines(h.bufs().history, 0, -1, false), '\\n')"),
        "moved and answered"
      )
      c.lua("vim.api.nvim_win_close(h.win(), true)")
      c.settle()
      T.eq(c.lua("return { h.valid(), closed, #vim.api.nvim_list_tabpages() }"), { false, { "window" }, 1 })
    end)
  end)
end

T.it("T from a floating chat, and the window moved to another tab by the API, keep the box with it", function()
  for _, where in ipairs({ "input", "history" }) do
    with_child(30, { float = true }, function(c)
      c.focus(where)
      local s = c.keys("<C-w>T")
      T.eq({ s.tabs, s.layout, s.valid, s.closed, s.boxes, s.same_tab, s.fits }, { 2, "chat", true, 0, 1, true, true })
    end)
  end
  with_child(30, { before = "vim.o.showtabline = 2" }, function(c)
    local before = c.state()
    c.lua(
      [[
      vim.cmd("tabnew")
      vim.api.nvim_win_set_config(win, { split = "right", win = vim.api.nvim_get_current_win() })
      vim.api.nvim_win_set_width(win, ...)
    ]],
      before.size.chat[1]
    )
    c.settle()
    c.lua("require('obelus.chatview').refresh()")
    local s = c.state()
    T.eq(s.size.chat, before.size.chat, "the same size, so the same place in its window")
    T.eq({ s.valid, s.closed, s.boxes, s.same_tab, s.fits }, { true, 0, 1, true, true })
  end)
end)

T.it("T from a chat that is alone in its tab is refused, and nothing changes", function()
  for _, how in ipairs({ { "input", "<C-w>T" }, { "input", ":wincmd T<CR>" }, { "history", "<C-w>T" } }) do
    with_child(30, nil, function(c)
      c.lua("vim.api.nvim_win_close(plan, true)")
      c.focus(how[1])
      local s = c.keys(how[2])
      T.eq(
        { s.tabs, s.layout, s.valid, s.closed, s.boxes, s.same_tab, s.fits },
        { 1, "chat", true, 0, 1, true, true },
        vim.inspect(how)
      )
    end)
  end
end)

T.it("closing the view's window ends it when its buffer is in another window, which is not a moved view", function()
  for _, keys in ipairs({
    ":split<CR>:wincmd p<CR>:close<CR>",
    ":tab split | tabprevious | close<CR>",
    ":tab split<CR>:tabprevious<CR>:close<CR>",
  }) do
    with_child(30, nil, function(c)
      c.focus("history")
      c.lua("old = win")
      c.send(keys)
      c.settle()
      -- the split may be the current one: close the window the view is in
      if c.lua("return vim.api.nvim_win_is_valid(old)") then
        c.lua("vim.api.nvim_win_close(old, true)")
        c.settle()
      end
      T.eq(c.lua("return { h.valid(), closed }"), { false, { "window" } }, keys)
    end)
  end
end)

-- 3. size and move keys from the reply box -----------------------------------

-- the reproduction's 18 size actions, and counts on both sides of <C-w>
local SIZES = {
  "8<C-w><lt>",
  "8<C-w>>",
  "<C-w><lt>",
  "<C-w>>",
  "3<C-w>+",
  "3<C-w>-",
  "<C-w>+",
  "<C-w>-",
  "50<C-w>|",
  "12<C-w>_",
  "<C-w>|",
  "<C-w>_",
  ":resize 12<CR>",
  ":resize +3<CR>",
  ":resize -3<CR>",
  ":vertical resize 50<CR>",
  ":vertical resize +8<CR>",
  ":vertical resize -8<CR>",
  "3<C-w>2+",
  "2<C-w>3<lt>",
  "3<C-w>_",
  ":resize 3<CR>",
  ":resize<CR>",
  ":vert res<CR>",
  ":wincmd +<CR>",
  ":5wincmd -<CR>",
  ":4wincmd ><CR>",
  ":silent! resize -7<CR>",
  ":resize 12<Esc>",
  ":resize 3<Esc>",
  ":3resize 5<CR>",
}

-- what a key does from the history and from the box, each in a new child
local function both(keys, opts, n)
  local got = {}
  for _, where in ipairs({ "history", "input" }) do
    with_child(n or 30, opts, function(c)
      c.focus(where)
      local before = c.state()
      local s = c.keys(keys)
      s.err = c.lua("return vim.v.errmsg")
      got[#got + 1] = s
      got[where] = { before = before, after = s }
    end)
  end
  return got[1], got[2], got
end

T.it("sizes: every size key and command in the box changes the chat window as from the history", function()
  for _, opts in ipairs({ { below = true }, { float = true } }) do
    for _, keys in ipairs(SIZES) do
      local from_history, from_box, got = both(keys, opts)
      local what = keys .. (opts.float and " (float)" or "")
      T.eq(from_box.size, from_history.size, what)
      T.eq(from_box.layout, from_history.layout, what)
      T.eq(from_box.cur, "box", what)
      T.ok(from_box.fits, what .. ": the box does not fit: " .. vim.inspect(from_box.box))
      T.eq(from_box.box[2], 3, what)
      if opts.float then
        T.eq(from_box.size.plan, got.input.before.size.plan, what .. ": another window changed")
      end
    end
  end
end)

T.it("sizes: the user's own maps in the box, and a count typed before them", function()
  local function map(rhs)
    return { below = true, before = ("vim.keymap.set('n', '<F5>', %s)"):format(rhs) }
  end
  for _, rhs in ipairs({
    "'<Cmd>resize +2<CR>'",
    "'<cmd>resize 12<cr>'",
    "'<Cmd>vertical resize -2<CR>'",
    "':vertical resize 50<CR>'",
    "'<Cmd>wincmd +<CR>'",
    "'5<C-w>-'",
    "'12<C-w>_'",
    "'<C-w>|'",
  }) do
    local from_history, from_box = both("<F5>", map(rhs))
    T.eq(from_box.size, from_history.size, rhs)
    T.ok(from_box.fits, rhs)
    T.eq(from_box.cur, "box", rhs)
  end
end)

T.it("sizes: a box that Neovim left at another size is put right, whatever changed it", function()
  with_child(30, { below = true }, function(c)
    c.focus("history")
    local before = c.state()
    -- not from the box: nothing is passed on
    c.lua("vim.api.nvim_win_set_width(box(), 20) vim.api.nvim_win_set_height(box(), 9)")
    local s = c.state()
    T.ok(s.fits)
    T.eq({ s.size, s.box }, { before.size, before.box })
    -- from the box, but not by a key
    c.focus("input")
    c.lua("vim.cmd('vertical resize 20') vim.cmd('resize 9')")
    s = c.state()
    T.ok(s.fits)
    T.eq({ s.size, s.box }, { before.size, before.box }, "an API call in the box")
  end)
end)

T.it("sizes: a map in the box that changes the screen or the chat window sizes nothing twice", function()
  for _, rhs in ipairs({
    "function() vim.o.columns = 60 end",
    "function() vim.o.lines = 12 end",
    "function() vim.api.nvim_win_set_width(h.win(), 40) vim.cmd('vertical resize 30') end",
  }) do
    local opts = { below = true, before = ("vim.keymap.set('n', '<F5>', %s)"):format(rhs) }
    local got = {}
    for _, where in ipairs({ "history", "input" }) do
      with_child(30, opts, function(c)
        if where == "history" then
          c.lua("vim.keymap.set('n', '<F5>', loadstring('return ' .. ...)())", (rhs:gsub(" vim.cmd%(.*%) end", " end")))
        end
        c.focus(where)
        got[where] = c.keys("<F5>")
      end)
    end
    T.eq(got.input.size, got.history.size, rhs)
    T.ok(got.input.fits, rhs)
  end
end)

T.it("sizes: a map still works after the chat changed size under a box that did not move", function()
  local opts = { below = true, before = "vim.keymap.set('n', '<F5>', '<Cmd>resize +2<CR>')" }
  with_child(1, opts, function(c) -- a short history: its box stays right under it
    c.focus("history")
    c.keys("30<C-w>_")
    c.focus("input")
    T.eq(c.keys("<F5>").size.chat[2], 32)
    T.eq(c.keys("<F5>").size.chat[2], 34)
  end)
end)

T.it("sizes: a digit that is another key's argument is no count", function()
  for _, keys in ipairs({
    "f5<C-w>+",
    "r5<C-w>+",
    '"5<C-w>+',
    "3<Esc><C-w>+",
    "i5<Esc><C-w>+",
    '2"5<C-w>+',
    "m5<C-w>2+",
  }) do
    local got = {}
    for _, where in ipairs({ "history", "input" }) do
      with_child(30, { below = true, chat = { close_esc = false } }, function(c)
        c.focus(where)
        -- (the history takes no text: the same command without the typing)
        got[where] = c.keys(where == "history" and keys:gsub("^i5<Esc>", ""):gsub("^r5", "") or keys).size
      end)
    end
    T.eq(got.input, got.history, keys)
  end
end)

T.it("sizes: terminal resizes and 'equalalways' never size the chat as the box; no drift, no loop", function()
  with_child(30, { below = true }, function(c)
    c.focus("input")
    c.lua([[
      resized = 0
      vim.api.nvim_create_autocmd("WinResized", { callback = function() resized = resized + 1 end })
      h.set_draft("and then?") h.send()
      sends[1]({ type = "start" })
      ticks = vim.uv.new_timer()
      ticks:start(5, 5, vim.schedule_wrap(function()
        sends[1]({ type = "delta", text = "word " })
      end))
    ]])
    local start = c.state()
    c.resize(60, 12)
    c.state()
    c.resize(140, 45)
    local first = c.state() -- Neovim may share the rows differently once
    for i = 1, 20 do
      c.resize(60 + i, 12)
      c.state()
      c.resize(140, 45)
      local s = c.state()
      T.eq({ s.size, s.box, s.fits, s.cur }, { first.size, first.box, true, "box" }, "terminal, round " .. i)
    end
    for i = 1, 20 do
      c.lua("vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), false, { split = 'left', win = -1 })")
      local s = c.state()
      T.ok(s.fits, "split, round " .. i)
      c.lua([[
        for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          if name(w) == "other" then vim.api.nvim_win_close(w, true) end
        end
      ]])
      c.settle()
    end
    c.lua("vim.cmd('wincmd =')")
    local even = c.state()
    local n = c.lua("return resized")
    vim.wait(300)
    T.eq(c.lua("return resized"), n, "WinResized keeps firing")
    local s = c.state()
    T.eq({ s.size, s.box }, { even.size, even.box }, "a streaming reply changed a size")
    T.ok(start.fits and s.fits)
    c.lua("ticks:stop() ticks:close()")
  end)
end)

T.it("moves: H J K L r R x = from the box do what they do from the history", function()
  for _, opts in ipairs({ vim.empty_dict(), { below = true } }) do
    for _, k in ipairs({ "H", "J", "K", "L", "r", "R", "x", "=", "<C-r>", "<C-x>", "2x" }) do
      local keys = k == "2x" and "2<C-w>x" or "<C-w>" .. k
      local from_history, from_box = both(keys, opts)
      local what = keys .. (opts.below and " (with a window below)" or "")
      T.eq({ from_box.layout, from_box.size }, { from_history.layout, from_history.size }, what)
      T.eq({ from_box.valid, from_box.boxes, from_box.fits, from_box.same_tab }, { true, 1, true, true }, what)
      T.eq((from_box.err or ""):match("E%d+"), (from_history.err or ""):match("E%d+"), what .. ": its error")
      -- the key's own focus, with the box for the history
      if from_history.cur == "chat" then
        T.eq(from_box.cur, "box", what)
      end
    end
  end
end)

T.it("moves: a typed :wincmd H J K L moves the chat too; x r R only give Neovim's error", function()
  for _, before in ipairs({ "", "vim.o.equalalways = false" }) do
    for _, k in ipairs({ "H", "J", "K", "L" }) do
      local what = k .. " " .. before
      local from_history, from_box = both(":wincmd " .. k .. "<CR>", { below = true, before = before })
      T.eq({ from_box.layout, from_box.size, from_box.fits }, { from_history.layout, from_history.size, true }, what)
      T.eq({ from_box.boxes, from_box.floats, from_box.cur }, { 1, 1, "box" }, what)
    end
  end
  for _, k in ipairs({ "x", "r", "R" }) do
    local _, s, got = both(":wincmd " .. k .. "<CR>", { below = true })
    T.eq({ s.layout, s.size, s.fits }, { got.input.before.layout, got.input.before.size, true }, k)
    T.contains(s.err, "E5602")
  end
end)

T.it("moves: <C-w> keys need no map, follow keys.chat.wincmd and give way to the user's own maps", function()
  -- the maps in the box that start with `prefix`
  local READ = [[
    local prefix, t = vim.keycode(...), {}
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(h.bufs().input, "n")) do
      if vim.startswith(vim.keycode(m.lhs), prefix) then
        t[#t + 1] = m.lhs .. " " .. (m.rhs or "(function)")
      end
    end
    return t
  ]]
  with_child(2, nil, function(c)
    c.focus("input")
    T.eq(c.lua(READ, "<C-w>"), {})
    T.eq(c.keys("<C-w>H").layout, "row(chat,plan)")
    T.eq(c.lua(READ, "<C-w>"), {})
  end)
  with_child(2, { below = true, chat = { wincmd = false } }, function(c)
    c.focus("input")
    local was = c.state()
    local s = c.keys("<C-w>r")
    T.eq({ s.layout, s.size, c.lua(READ, "<C-w>") }, { was.layout, was.size, {} })
    T.contains(c.lua("return vim.v.errmsg"), "E5602")
  end)
  -- another prefix: plain maps to the <C-w> keys
  with_child(2, { below = true, chat = { wincmd = "<Space>w" } }, function(c)
    c.focus("input")
    local maps = c.lua(READ, "<Space>w")
    T.eq({ #maps, #c.lua(READ, "<C-w>") }, { 11, 0 })
    T.ok(not table.concat(maps, " "):find("function", 1, true), vim.inspect(maps))
    T.eq(c.keys("2<Space>wx").layout, "row(plan,col(below,chat))")
    c.focus("input")
    T.eq(c.keys("<Space>wH").layout, "row(chat,plan,below)")
    c.lua("vim.keymap.set('n', '<Space>wL', function() hit = 'L' end)")
    c.settle()
    T.eq(c.keys("<Space>wL").layout, "row(chat,plan,below)")
    T.eq({ c.lua("return hit"), #c.lua(READ, "<Space>w") }, { "L", 10 })
    c.focus("history")
    c.lua("vim.keymap.del('n', '<Space>wL')")
    T.eq(c.keys("<Tab><Space>wL").layout, "row(plan,below,chat)")
  end)
  -- a map on one of the keys, and one that only starts with it
  with_child(2, {
    before = "vim.keymap.set('n', '<C-w>x', function() hit = 'x' end) vim.keymap.set('n', '<C-w>rr', function() hit = 'rr' end)",
  }, function(c)
    c.focus("input")
    c.keys("<C-w>x")
    T.eq(c.lua("return hit"), "x")
    c.keys("<C-w>rr")
    T.eq(c.lua("return hit"), "rr")
  end)
  -- one made in the history counts at once, also for keys typed ahead
  with_child(2, nil, function(c)
    c.focus("history")
    c.lua("vim.keymap.set('n', '<C-w>H', function() hit = 'H' end)")
    T.eq(c.keys("<Tab><C-w>H").layout, "row(plan,chat)")
    T.eq(c.lua("return hit"), "H")
  end)
end)

T.it("moves: keys typed ahead, macros, maps and fed keys go on in the box", function()
  for _, case in ipairs({
    { "<C-w>Hihello<Esc>", "row(chat,plan,below)" },
    { "<C-w>rihello<Esc>", "row(plan,col(below,chat))" },
    { "<C-w>=ihello<Esc>", "row(plan,col(chat,below))" },
    { "i<C-o><C-w>Hhello<Esc>", "row(chat,plan,below)" },
    { "<C-w>H<C-w>L<C-w>Kihello<Esc>", "col(chat,row(plan,below))" },
    { "@q", "row(chat,plan,below)", "vim.fn.setreg('q', vim.keycode('<C-w>Hihello<Esc>'))" },
    { "@q", "row(plan,col(below,chat))", "vim.fn.setreg('q', vim.keycode('3<C-w>+<C-w>rihello<Esc>'))" },
    { "<F5>", "row(chat,plan,below)", "vim.keymap.set('n', '<F5>', '<C-w>Hihello<Esc>')" },
    {
      "<F5>",
      "row(chat,plan,below)",
      "vim.keymap.set('n', '<F5>', function() vim.api.nvim_feedkeys(vim.keycode('<C-w>Hihello<Esc>'), 'n', false) end)",
    },
    { "<C-w>Hihello<Esc>", "row(chat,plan,below)", "vim.o.eventignore = 'CursorMoved'", false },
  }) do
    local keys, layout, before, ahead = unpack(case, 1, 4)
    with_child(2, { below = true, before = before, chat = { close_esc = false, close = false } }, function(c)
      c.focus("input")
      if ahead == false then -- (no keys typed ahead: SafeState comes first)
        c.keys(keys:sub(1, 6))
        keys = keys:sub(7)
      end
      local s, what = c.keys(keys), vim.inspect(case)
      T.eq({ s.text, s.layout, s.cur, s.fits, s.boxes }, { "hello", layout, "box", true, 1 }, what)
    end)
  end
end)

for _, ignore in ipairs({ "CursorMoved", "SafeState", "CursorMoved+SafeState" }) do
  for _, m in ipairs({
    { "H", "row(chat,plan,below)", 1 },
    { "=", "row(plan,col(chat,below))", 1 },
    { "r", "row(plan,col(below,chat))", 1 },
    { "T", "chat", 2 },
  }) do
    T.it(("moves: keys typed ahead go on in the box, %s ignored, <C-w>%s"):format(ignore, m[1]), function()
      local before = ("vim.o.eventignore = %q"):format((ignore:gsub("%+", ",")))
      with_child(2, { below = true, before = before, chat = { close_esc = false, close = false } }, function(c)
        c.focus("input")
        local s = c.keys("<C-w>" .. m[1] .. "ihello<Esc>")
        T.eq({ s.text, s.layout, s.tabs, s.cur, s.fits, s.boxes }, { "hello", m[2], m[3], "box", true, 1 })
        T.eq(c.lua("return vim.v.errmsg"), "")
      end)
    end)
  end
end

T.it("moves: a key that code reads or runs in the chat window after a move does not end it", function()
  local before = [[vim.api.nvim_create_autocmd("CursorMoved", { callback = function()
    if seen == nil and vim.api.nvim_get_current_win() == h.win() then
      vim.cmd("normal! zz")
      seen = name(vim.api.nvim_get_current_win())
    end
  end })]]
  with_child(2, { below = true, chat = { close_esc = false, close = false } }, function(c)
    c.lua(before)
    c.focus("input")
    local s = c.keys("<C-w>H")
    T.eq({ c.lua("return seen"), s.layout, s.cur, s.fits, s.boxes }, { "chat", "row(chat,plan,below)", "box", true, 1 })
  end)
end)

T.it("moves: our map is back when the user's own went, also for keys typed ahead", function()
  with_child(2, { before = "vim.keymap.set('n', '<C-w>H', function() hit = 'H' end)" }, function(c)
    c.focus("history")
    c.lua("vim.keymap.del('n', '<C-w>H')")
    T.eq(c.keys("<Tab><C-w>H").layout, "row(chat,plan)")
    T.eq(c.lua("return hit"), vim.NIL)
  end)
  -- (unmapped, r is refused in the box)
  with_child(2, { below = true, before = "vim.keymap.set('n', '<C-w>r', '<Nop>')" }, function(c)
    c.focus("history")
    c.lua("vim.keymap.del('n', '<C-w>r')")
    T.eq(c.keys("<Tab><C-w>r").layout, "row(plan,col(below,chat))")
  end)
end)

T.it("moves: insert mode's <C-w> still deletes a word; wincmd h l p w from the box still leave it", function()
  with_child(2, nil, function(c)
    c.focus("input")
    T.eq(c.keys("ione two<C-w>").text, "one ")
    c.keys("<C-\\><C-n>")
    for _, k in ipairs({ "h", "p", "w" }) do
      c.focus("input")
      T.eq(c.keys("<C-w>" .. k).cur ~= "box", true, k)
      c.lua("vim.api.nvim_set_current_win(plan)")
      T.eq(c.keys("<C-w>l").cur, "box", "back with l after " .. k)
    end
  end)
end)

-- 4. the review's findings F1 to F8 ------------------------------------------

T.it("F1: a plugin that sizes the box while a key runs in it never sizes the chat", function()
  for _, key in ipairs({ "l", "x", "<F5>" }) do
    for _, rows in ipairs({ 8, 1 }) do
      with_child(30, { below = true }, function(c)
        c.focus("input")
        c.lua(
          [[
            h.set_draft("abcdef")
            vim.keymap.set("n", "<F5>", function() vim.cmd("normal! l") end)
            ran = 0
            local rows = ...
            vim.api.nvim_create_autocmd({ "CursorMoved", "TextChanged" }, {
              buffer = h.bufs().input,
              callback = function()
                ran = ran + 1
                vim.api.nvim_win_set_height(box(), rows)
              end,
            })
          ]],
          rows
        )
        local before = c.state()
        c.lua("ran = 0")
        local s, what = c.keys(key), key .. ", " .. rows .. " rows"
        T.ok(c.lua("return ran") > 0, what .. ": the plugin did not run")
        T.eq({ s.size, s.layout, s.fits, s.box }, { before.size, before.layout, true, { 68, 3 } }, what)
      end)
    end
  end
end)

T.it("F1: a size key that a plugin's change of the box comes with is not passed on", function()
  -- (made before Obelus's own WinResized hook, so it runs first)
  local before = [[
    vim.api.nvim_create_autocmd("WinResized", {
      callback = function()
        if armed then
          armed = nil
          vim.api.nvim_win_set_height(box(), 9)
        end
      end,
    })
  ]]
  with_child(30, { below = true, before = before }, function(c)
    c.focus("input")
    local was = c.state()
    c.lua("armed = true")
    local s = c.keys("<C-w>+")
    T.eq(c.lua("return armed"), vim.NIL, "the plugin did not run")
    T.eq({ s.size, s.box, s.fits }, { was.size, was.box, true })
  end)
end)

T.it("F2: a global map made while the box has focus runs, with nowait and without", function()
  for _, nowait in ipairs({ false, true }) do
    for _, later in ipairs({ 0, 20 }) do
      with_child(2, nil, function(c)
        c.focus("input")
        local before = c.state()
        c.lua(
          [[
            local nowait, later = ...
            hit = 0
            local function map()
              vim.keymap.set("n", "<C-w>H", function() hit = hit + 1 end, { nowait = nowait })
            end
            if later > 0 then vim.defer_fn(map, later) else map() end
          ]],
          nowait,
          later
        )
        vim.wait(80)
        local s = c.keys("<C-w>H")
        T.eq({ c.lua("return hit"), s.layout, s.size }, { 1, before.layout, before.size })
        -- without theirs, ours is back
        c.lua("vim.keymap.del('n', '<C-w>H')")
        T.eq(c.keys("<C-w>H").layout, "row(chat,plan)")
      end)
    end
  end
end)

T.it("F2: a nowait <C-w> map made while the box has focus does not wait for a second key", function()
  with_child(2, { before = "vim.o.timeoutlen = 1200" }, function(c)
    c.focus("input")
    local before = c.state()
    c.lua([[
      vim.keymap.set("n", "<F8>", function() from = vim.uv.hrtime() end)
      vim.keymap.set("n", "<C-w>", function() took = (vim.uv.hrtime() - from) / 1e6 end, { nowait = true })
    ]])
    c.settle()
    c.send("<F8><C-w>")
    vim.wait(1600) -- past 'timeoutlen'
    local s = c.state()
    local took = c.lua("return took")
    T.ok(type(took) == "number" and took < 500, "the map ran after " .. tostring(took) .. " ms")
    T.eq({ s.layout, s.size }, { before.layout, before.size })
  end)
end)

T.it("F3: a digit that belongs to a mark command is no count", function()
  for _, keys in ipairs({
    "g'5<C-w>+",
    "g`5<C-w>+",
    "2g'5<C-w>+",
    "gr5<C-w>+",
    "'5<C-w>+",
    "f<C-w><C-w>+",
    "zug<C-w>+",
    "ma<C-w>+",
  }) do
    local got = {}
    for _, where in ipairs({ "history", "input" }) do
      with_child(30, { below = true, chat = { close_esc = false } }, function(c)
        c.lua("h.set_draft('abc')")
        c.focus(where)
        -- (the history takes no text and has other marks: the size key alone)
        got[where] = c.keys(where == "history" and "<C-w>+" or keys)
      end)
    end
    T.eq(got.input.size, got.history.size, keys)
    T.ok(got.input.fits, keys)
  end
end)

T.it("F4: a resize with a range sizes the window it names and no other", function()
  with_child(30, { below = true }, function(c)
    c.focus("input")
    local before = c.state()
    local nr = c.lua("return { box = vim.fn.winnr(), chat = vim.fn.win_id2win(h.win()) }")
    for _, line in ipairs({
      ":%dresize 8<CR>",
      ":%dresize 8 | echo<CR>",
      ":vertical %dresize 30<CR>",
      ":%dresize +5<CR>",
    }) do
      local s = c.keys(line:format(nr.box))
      T.eq({ s.size, s.box, s.fits }, { before.size, before.box, true }, line .. " on the box")
    end
    local s = c.keys((":%dresize 14<CR>"):format(nr.chat))
    T.eq({ s.size.chat, s.fits, s.cur }, { { before.size.chat[1], 14 }, true, "box" }, "on the chat")
    s = c.keys((":vertical %dresize 50<CR>"):format(nr.chat))
    T.eq({ s.size.chat, s.fits, s.cur }, { { 50, 14 }, true, "box" }, "on the chat's width")
  end)
end)

T.it("F5: a hook that closes the old window during :tab split ends the view, once", function()
  for _, event in ipairs({ "WinNew", "WinEnter", "TabNew", "TabEnter", "TabNewEntered" }) do
    for _, script in ipairs({ false, true }) do
      with_child(30, { below = true }, function(c)
        c.focus("history")
        c.lua(
          [[
            local event, script = ...
            old = h.win()
            if script then
              vim.cmd(("autocmd %s * ++once ++nested call win_gotoid(%d) | close"):format(event, old))
            else
              vim.api.nvim_create_autocmd(event, {
                once = true,
                nested = true,
                callback = function()
                  vim.api.nvim_set_current_win(old)
                  vim.api.nvim_win_close(old, true)
                end,
              })
            end
          ]],
          event,
          script
        )
        c.send(":tab split<CR>")
        c.settle()
        local got = c.lua("return { h.valid(), closed, vim.api.nvim_win_is_valid(old) }")
        T.eq(got, { false, { "window" }, false }, event .. (script and ", Vim script" or ", Lua"))
      end)
    end
  end
end)

T.it("F5: closing the old window from the new tab is no move, also with TabNewEntered ignored", function()
  with_child(30, { below = true, before = "vim.o.eventignore = 'TabNewEntered'" }, function(c)
    c.focus("history")
    local old = c.lua("old = h.win() return old")
    c.send((":tab split | call nvim_win_close(%d, v:true)<CR>"):format(old))
    c.settle()
    T.eq(c.lua("return { h.valid(), closed, vim.api.nvim_win_is_valid(old) }"), { false, { "window" }, false })
  end)
end)

T.it("F5: T run by a Lua map, a Vim script function and a sourced script keeps the view", function()
  for _, before in ipairs({
    "vim.keymap.set('n', '<F5>', function() vim.cmd('wincmd T') end)",
    "vim.cmd('function! G() \\n wincmd T \\n endfunction') vim.keymap.set('n', '<F5>', '<Cmd>call G()<CR>')",
    [[
      local path = vim.fn.tempname() .. ".vim"
      vim.fn.writefile({ "wincmd T" }, path)
      vim.keymap.set("n", "<F5>", "<Cmd>source " .. path .. "<CR>")
    ]],
  }) do
    for _, where in ipairs({ "history", "input" }) do
      with_child(30, { below = true, before = before }, function(c)
        c.focus(where)
        local s, what = c.keys("<F5>"), before .. ", " .. where
        T.eq({ s.tabs, s.layout, s.valid, s.closed }, { 2, "chat", true, 0 }, what)
        T.eq({ s.boxes, s.same_tab, s.fits }, { 1, true, true }, what)
      end)
    end
  end
end)

T.it("F5: a hook that runs keys, redraws or waits does not break a real T", function()
  for _, event in ipairs({ "WinNew", "WinEnter", "TabNew", "TabEnter" }) do
    for _, body in ipairs({ "vim.cmd('normal! zz')", "vim.cmd('redraw')", "vim.wait(20)" }) do
      for _, where in ipairs({ "history", "input" }) do
        with_child(30, { below = true }, function(c)
          c.focus(where)
          c.lua(
            "local event, body = ... vim.api.nvim_create_autocmd(event, { callback = function() load(body)() end })",
            event,
            body
          )
          c.send("<C-w>T")
          vim.wait(200) -- a hook that waits also answers RPC, in the middle of the move
          local s, what = c.state(), event .. ", " .. body .. ", " .. where
          T.eq({ s.tabs, s.layout, s.valid, s.closed }, { 2, "chat", true, 0 }, what)
          T.eq({ s.boxes, s.same_tab, s.fits }, { 1, true, true }, what)
        end)
      end
    end
  end
end)

-- the chat window, its view and the box stay as they were
local function nothing_changes(keys, before)
  with_child(30, { below = true, before = before }, function(c)
    c.focus("input")
    local was = c.state()
    local s = c.keys(keys)
    T.eq({ s.size, s.layout, s.fits, s.box, s.top }, { was.size, was.layout, true, was.box, was.top }, before or keys)
  end)
end

T.it("F6: a size that is certain to run is exact, however the map runs it", function()
  local plug = "vim.keymap.set('n', '<F5>', '<Plug>(Size)', { remap = true }) vim.keymap.set('n', '<Plug>(Size)', "
  for _, before in ipairs({
    "vim.keymap.set('n', '<F5>', function() return '12<C-w>_' end, { expr = true })",
    "vim.keymap.set('n', '<F5>', function() return ':resize +2<CR>' end, { expr = true })",
    plug .. "'<Cmd>resize 12<CR>')",
    plug .. "'12<C-w>_')",
    "vim.keymap.set('n', '<F5>', '<Cmd>resize 12 | vertical resize 50<CR>')",
    [[vim.keymap.set('n', '<F5>', '<Cmd>execute "resize 12"<CR>')]],
    [[vim.fn.setreg("q", vim.keycode("12<C-w>_2<C-w>+")) vim.keymap.set("n", "<F5>", "@q")]],
  }) do
    for _, opts in ipairs({ { below = true, before = before }, { float = true, before = before } }) do
      local from_history, from_box = both("<F5>", opts)
      local what = before .. (opts.float and " (float)" or "")
      T.eq({ from_box.size, from_box.layout }, { from_history.size, from_history.layout }, what)
      T.ok(from_box.fits, what)
    end
  end
end)

T.it("F3: a count before a register, where the count and no count both fit the box", function()
  for _, opts in ipairs({ { below = true }, { float = true } }) do
    for _, keys in ipairs({ '60"a<C-w>_', '60"5<C-w>_', '42"a<C-w>_', '"a60<C-w>_', '200"a<C-w>|' }) do
      local from_history, from_box = both(keys, opts)
      T.eq({ from_box.size, from_box.fits }, { from_history.size, true }, keys .. (opts.float and " (float)" or ""))
    end
  end
  -- a box one row under the limit: 5 rows more and 1 row more are the same to it
  with_child(30, { below = true }, function(c)
    local max = c.lua("return require('obelus.chatview').LOOK.box_rows.max")
    c.lua("h.set_draft(('line\\n'):rep(...))", max + 2)
    c.resize(140, max + 4)
    c.focus("history")
    c.keys("4<C-w>_") -- room to grow
    c.focus("input")
    local was = c.state()
    T.eq(was.size.chat[2], 4)
    T.eq(was.box[2], max, "the box's rows")
    local s = c.keys('5"a<C-w>+')
    T.eq({ s.size, s.box }, { was.size, was.box }, "a guess")
  end)
end)

T.it("F6: the map of the current mode counts, not another mode's", function()
  local maps = "vim.keymap.set('x', '<F5>', '<Cmd>resize 12<CR>') vim.keymap.set('n', '<F5>', '<Cmd>resize 9<CR>') "
  local from_history, from_box = both("v<F5><Esc>", { below = true, before = maps })
  T.eq({ from_box.size, from_box.fits }, { from_history.size, true }, "visual")
  -- insert mode's map changes the box to what visual mode's would
  local api = "vim.keymap.set('i', '<F5>', '<Cmd>lua vim.api.nvim_win_set_height(0, 12)<CR>')"
  nothing_changes("i<F5><C-\\><C-n>", maps .. api)
end)

T.it("F6: a size in a line of only size commands, an :execute, z{height}<CR> and several keys is exact", function()
  for _, keys in ipairs({
    ":execute 'resize 12'<CR>",
    ':execute "vertical resize 50"<CR>',
    ":resize 12 | vertical resize 50<CR>",
    ":resize 12 | resize +3<CR>",
    ":resize -1 | resize 2<CR>",
    ":resize 12 | execute 'resize +3'<CR>",
    "z12<CR>",
    "z5<CR>",
    "3<C-w>+2<C-w>-",
  }) do
    for _, opts in ipairs({ { below = true }, { float = true } }) do
      local from_history, from_box = both(keys, opts)
      local what = keys .. (opts.float and " (float)" or "")
      T.eq({ from_box.size, from_box.layout }, { from_history.size, from_history.layout }, what)
      T.ok(from_box.fits, what)
    end
  end
end)

T.it("F6: a map whose size command is not certain to run leaves the chat alone", function()
  for _, rhs in ipairs({
    "function() vim.cmd('resize +2') end",
    "function() vim.cmd('resize 12') end",
    "function() vim.cmd('resize ' .. (6 * 2)) end",
    "function() vim.api.nvim_win_set_height(0, 12) end",
    "function() if vim.g.x then vim.cmd('resize 3') end end",
    "function() return '<Cmd>resize 12<CR>' end, { expr = true }",
    "'<Cmd>lua vim.api.nvim_win_set_height(0, 2)<CR><Cmd>resize 2<CR>'",
    "'<Cmd>resize 12<CR><Cmd>let g:x = 1<CR>'",
  }) do
    nothing_changes("<F5>", "vim.keymap.set('n', '<F5>', " .. rhs .. ")")
  end
  nothing_changes(
    "<F5>",
    "vim.cmd('function! G() \\n let n = 12 \\n execute \"resize\" n \\n endfunction') vim.keymap.set('n', '<F5>', '<Cmd>call G()<CR>')"
  )
end)

-- 5. the recheck's findings -------------------------------------------------

T.it("recheck: a line with any other command is not passed on, whether it stops half-way or not", function()
  for _, keys in ipairs({
    ":resize -1 | call NoSuchFunction() | resize 2<CR>",
    ":resize -1 | throw 'stop' | resize 2<CR><CR>", -- (its error waits for a key)
    ":resize -1 | if 0 | resize 2 | endif<CR>",
    ":resize 12 | let g:x = 1<CR>",
    ":let g:x = 1 | resize 12<CR>",
    ":resize 3 | echo<CR>",
  }) do
    nothing_changes(keys)
  end
end)

T.it("recheck: text that only looks like a size command is no proof, also when it fits", function()
  local api = "vim.api.nvim_win_set_height(0, 12)"
  for _, rhs in ipairs({
    "function() local _ = 'resize 12' " .. api .. " end",
    "function() vim.g.x = 'resize +9' " .. api .. " end",
    "function() vim.g.x = 'resize 12' " .. api .. " return '<Ignore>' end, { expr = true }",
  }) do
    nothing_changes("<F5>", "vim.keymap.set('n', '<F5>', " .. rhs .. ")")
  end
  nothing_changes(':execute "lua ' .. api .. '" | let g:x = "a | resize 12"<CR>')
  nothing_changes(":let g:x = 'a | resize 12 |' | call nvim_win_set_height(0, 12)<CR>")
end)

T.it("recheck: keys that a function or a :normal runs are not passed on; a key after it is", function()
  -- one row less, and then the size that this gives the box
  local nested = [[function() vim.cmd("normal! " .. vim.keycode("<C-w>-")) vim.api.nvim_win_set_height(0, 2) end]]
  nothing_changes("<F5>", "vim.keymap.set('n', '<F5>', " .. nested .. ")")
  nothing_changes(":normal! 3<C-v><C-w>+<CR>")
  with_child(
    30,
    { below = true, before = "vim.keymap.set('n', '<F5>', function() vim.api.nvim_win_set_height(0, 2) end)" },
    function(c)
      c.focus("input")
      local rows = c.state().size.chat[2]
      T.eq(c.keys("<F5><C-w>+").size.chat[2], rows + 1)
    end
  )
end)

T.it("recheck: a <C-w> map made by a key typed ahead of it runs, not ours", function()
  local hit = "function() hit, count = (hit or 0) + 1, vim.v.count end"
  for _, case in ipairs({
    { "<C-w>H", "<C-w>H", {} },
    { "<C-w>H", "<C-w>H", { nowait = true } },
    { "<C-w>H", "3<C-w>H", {}, 3 },
    { "<C-w>HH", "<C-w>HH", {} },
    { "<C-w>", "<C-w>", { nowait = true } },
  }) do
    local lhs, keys, opts, count = unpack(case)
    local before = ("vim.keymap.set('n', '<F6>', function() vim.keymap.set('n', '%s', %s, %s) end)"):format(
      lhs,
      hit,
      vim.inspect(opts)
    )
    with_child(2, { before = before }, function(c)
      c.focus("input")
      local was = c.state()
      local s, what = c.keys("<F6>" .. keys), vim.inspect(case)
      T.eq({ c.lua("return hit"), c.lua("return count") }, { 1, count or 0 }, what)
      T.eq({ s.layout, s.size, s.cur }, { was.layout, was.size, "box" }, what)
    end)
  end
end)

T.it("F7: counted moves do what they do from the history, or are refused with nothing changed", function()
  for _, keys in ipairs({ "<C-w>2x", "<C-w>2r", "<C-w>2R", "2<C-w>2r", "3<C-w>2R", "2<C-w>x", "2<C-w>r" }) do
    local from_history, from_box, got = both(keys, { below = true })
    if (from_box.err or ""):find("E5602", 1, true) then
      local was = got.input.before
      T.eq({ from_box.size, from_box.layout }, { was.size, was.layout }, keys .. ", refused")
    else
      T.eq({ from_box.size, from_box.layout }, { from_history.size, from_history.layout }, keys)
    end
    T.ok(from_box.fits, keys)
  end
  for _, before in ipairs({ "", "vim.o.equalalways = false" }) do
    for _, keys in ipairs({
      ":12wincmd J<CR>",
      ":2wincmd J<CR>",
      ":12wincmd K<CR>",
      ":2wincmd K<CR>",
      ":30wincmd L<CR>",
      ":2wincmd L<CR>",
      ":30wincmd H<CR>",
      ":wincmd J<CR>",
      "<C-w>12J",
      "<C-w>30L",
      "2<C-w>6K",
      "12<C-w>J",
    }) do
      local from_history, from_box = both(keys, { below = true, before = before })
      local what = keys .. " " .. before
      T.eq({ from_box.layout, from_box.size }, { from_history.layout, from_history.size }, what)
      T.eq({ from_box.boxes, from_box.floats, from_box.cur, from_box.fits }, { 1, 1, "box", true }, what)
    end
  end
end)

-- (`old`: the function of Obelus's own map, if it has one)
local OLD = [[
  local old = vim.fn.maparg("<C-w>H", "n", false, true).callback or function() vim.cmd("wincmd H") end
  local ibuf = h.bufs().input
]]

T.it("moves: the cursor is in the box for the last CursorMoved and WinEnter, and for every redraw", function()
  for _, keys in ipairs({ "<C-w>H", "<C-w>r", "<C-w>=", "<C-w>T", "<C-w>2r" }) do
    with_child(30, { below = true }, function(c)
      c.focus("input")
      c.lua([[
        at = {}
        for _, e in ipairs({ "CursorMoved", "WinEnter" }) do
          vim.api.nvim_create_autocmd(e, { callback = function() at[e] = name(vim.api.nvim_get_current_win()) end })
        end
        drawn = {}
        vim.api.nvim_set_decoration_provider(vim.api.nvim_create_namespace("drawn"), {
          on_start = function() drawn[name(vim.api.nvim_get_current_win())] = true end,
        })
      ]])
      local s = c.keys(keys)
      T.eq({ s.cur, c.lua("return at") }, { "box", { CursorMoved = "box", WinEnter = "box" } }, keys)
      T.eq(c.lua("return drawn"), { box = true }, keys .. ": a redraw")
    end)
  end
end)

T.it("recheck: a wrapper runs once for each key, however it is made (at most 20 calls)", function()
  local wrapper = [[
    calls = 0
    local function wrapper()
      calls = calls + 1
      if calls > 20 then return end
      %s
      old()
    end
  ]]
  local restore = wrapper:format("vim.keymap.set('n', '<C-w>H', old, { buffer = ibuf, desc = 'restored' })")
  for what, case in pairs({
    restores = { restore .. "vim.keymap.set('n', '<C-w>H', wrapper)", "<C-w>H" },
    ["restores, another key"] = {
      restore .. "vim.keymap.set('n', '<C-w>H', wrapper) vim.keymap.set('n', '<F6>', wrapper, { buffer = ibuf })",
      "<F6>",
    },
    ["made in the same burst, another key"] = {
      wrapper:format("") .. [[
        vim.keymap.set("n", "<F5>", function()
          vim.keymap.set("n", "<C-w>H", wrapper)
          vim.keymap.set("n", "<F6>", wrapper)
        end)
      ]],
      "<F5><F6>",
    },
    ["local, with our desc"] = {
      wrapper:format("")
        .. "vim.keymap.set('n', '<C-w>H', wrapper, { buffer = ibuf, desc = 'obelus: window command on the chat window' })",
      "<C-w>H",
    },
  }) do
    with_child(30, { below = true }, function(c)
      c.focus("input")
      c.lua(OLD .. case[1])
      c.settle()
      c.send(case[2])
      vim.wait(150)
      c.state()
      T.eq(c.lua("return calls"), 1, what)
    end)
  end
end)

T.it("recheck: a user's own map to a saved function stays", function()
  with_child(30, { below = true }, function(c)
    c.focus("input")
    c.lua(OLD .. "saved = old vim.keymap.set('n', '<F6>', old, { buffer = true, desc = 'my alias' })")
    c.keys("l")
    T.ok(c.lua("return vim.fn.maparg('<F6>', 'n', false, true).callback == saved"), "it is gone")
  end)
end)

T.it("recheck: a nowait <C-w> map made in the same burst does not wait for a second key", function()
  with_child(2, { below = true, before = "vim.o.timeoutlen = 1200" }, function(c)
    c.focus("input")
    c.lua([[
      vim.keymap.set("n", "<F5>", function()
        from = vim.uv.hrtime()
        vim.keymap.set("n", "<C-w>", function() took = (vim.uv.hrtime() - from) / 1e6 end, { nowait = true })
      end)
    ]])
    c.settle()
    c.send("<F5><C-w>")
    vim.wait(1600) -- past 'timeoutlen'
    local took = c.lua("return took")
    T.ok(type(took) == "number" and took < 500, "the map ran after " .. tostring(took) .. " ms")
  end)
end)

T.it("recheck: a <C-w> trigger that reads the keys and feeds them again (which-key) changes nothing", function()
  -- as which-key does it: buffer-local and nowait, gone while the keys run
  local TRIGGER = [[
    local function add(buf)
      vim.keymap.set("n", "<C-w>", function()
        seen = (seen or 0) + 1
        local count, keys = vim.v.count, vim.keycode("<C-w>")
        repeat
          local k = vim.fn.getcharstr()
          keys = keys .. k
        until not k:find("^%d$")
        vim.keymap.del("n", "<C-w>", { buffer = buf })
        vim.api.nvim_feedkeys((count > 0 and count or "") .. keys, "mit", false)
        vim.defer_fn(function() add(buf) end, 30)
      end, { buffer = buf, nowait = true, desc = "which-key-trigger" })
    end
    add(h.bufs().input)
    add(h.bufs().history)
  ]]
  for _, keys in ipairs({
    "<C-w>H",
    "<C-w>J",
    "<C-w>K",
    "<C-w>L",
    "<C-w>T",
    "<C-w>r",
    "<C-w>R",
    "<C-w>x",
    "<C-w>=",
    "12<C-w>J",
    "<C-w>12J",
    "2<C-w>x",
    "<C-w>2x",
    "<C-w>2r",
    "3<C-w>+",
    "<C-w>-",
    "8<C-w><lt>",
    "<C-w>>",
    "12<C-w>_",
    "50<C-w>|",
  }) do
    for _, slow in ipairs({ false, true }) do
      local got = {}
      for _, where in ipairs({ "history", "input" }) do
        with_child(30, { below = true, before = "vim.o.equalalways = false" }, function(c)
          c.focus(where)
          c.lua(TRIGGER)
          c.settle()
          if slow then
            for k in keys:gsub("<lt>", "\1"):gsub("<C%-w>", "\2"):gmatch(".") do
              c.send(k == "\1" and "<lt>" or k == "\2" and "<C-w>" or k)
              vim.wait(30)
            end
          else
            c.send(keys)
          end
          vim.wait(80)
          got[where] = c.state()
          T.eq(c.lua("return seen"), 1, keys .. ": the trigger")
          got[where].err = c.lua("return vim.v.errmsg")
        end)
      end
      local what, a, b = keys .. (slow and ", slow" or ""), got.history, got.input
      T.eq({ b.layout, b.size, b.tabs, b.err }, { a.layout, a.size, a.tabs, a.err }, what)
      T.eq({ b.valid, b.boxes, b.fits, b.same_tab }, { true, 1, true, true }, what)
    end
  end
end)

T.it(
  "recheck: code that sizes the box twice in one burst: the box is put right, and a size key after it counts",
  function()
    -- (Neovim reports the second, equal size to nobody)
    local before = "vim.keymap.set('n', '<F5>', function() vim.api.nvim_win_set_height(0, 2) end)"
    nothing_changes("<F5><F5>", before)
    with_child(30, { below = true, before = before }, function(c)
      c.focus("input")
      local rows = c.state().size.chat[2]
      local s = c.keys("<F5><F5><C-w>+")
      T.eq({ s.size.chat[2], s.box, s.fits }, { rows + 1, { 68, 3 }, true })
    end)
  end
)

T.it("recheck: keys of a :normal neither size nor move the chat, whatever runs after them; typed keys do", function()
  local api = "call nvim_win_set_height(0, 2)"
  for _, case in ipairs({
    { ':execute "normal! \\<lt>C-w>-" | ' .. api .. "<CR>" },
    { ':execute "normal! \\<lt>C-w>H" | call nvim_win_set_height(0, 12)<CR>' },
    { "<F5>", [[vim.keymap.set('n', '<F5>', '<Cmd>execute "normal! \\<C-w>-" | ]] .. api .. [[<CR>')]] },
    {
      "<F5>",
      [[vim.keymap.set('n', '<F5>', '<Cmd>execute "normal! \\<C-w>r" | call nvim_win_set_height(0, 12)<CR>')]],
    },
  }) do
    nothing_changes(unpack(case, 1, 2))
  end
  -- (the command line and the <Cmd> are done: the typed key counts)
  for _, case in ipairs({
    { ":let g:x = 1<CR>3<C-w>+" },
    { ":let g:x = 1<CR><C-w>r" },
    { ":let g:x = 1<CR><C-w>12J" },
    { "<F5>3<C-w>-", "vim.keymap.set('n', '<F5>', '<Cmd>let g:x = 1<CR>')" },
    { "<F5><C-w>x", "vim.keymap.set('n', '<F5>', function() vim.g.x = 1 end)" },
    -- (code reads the r, which is no command then)
    { "<F5>r<C-w>x", "vim.keymap.set('n', '<F5>', function() vim.fn.getcharstr() end)" },
    {
      "<F5>r<C-w>x",
      "vim.cmd('function! G() \\n call getchar() \\n endfunction') vim.keymap.set('n', '<F5>', '<Cmd>call G()<CR>')",
    },
  }) do
    local keys, before = case[1], (case[2] or "") .. " vim.o.equalalways = false"
    local from_history, from_box = both(keys, { below = true, before = before })
    T.eq({ from_box.layout, from_box.size, from_box.fits }, { from_history.layout, from_history.size, true }, keys)
  end
end)

T.it("recheck: a move whose count is not certain is refused, with the layout unchanged", function()
  local function lua(cmd)
    return ("vim.keymap.set('n', '<F5>', function() vim.cmd('%s') end)"):format(cmd)
  end
  for _, case in ipairs({
    { ":execute printf('%dwincmd J', 12)<CR>" },
    { ":execute printf('%dwincmd K', 2)<CR>" },
    { ":execute printf('%dwincmd L', 12)<CR>" },
    { ":execute printf('%dwincmd H', 30)<CR>" },
    { ":12wincmd J | let g:x = 1<CR>" },
    { ":let g:x = 1 | wincmd L<CR>" },
    { ':execute "normal! \\<lt>C-w>12J" | 2wincmd J<CR>' }, -- (its first count is read)
    { "<F5>", lua("12wincmd J") },
    { "<F5>", lua("wincmd L") },
    -- the key's count is read, but not what runs after it
    {
      "<F5>",
      [[vim.keymap.set('n', '<F5>', function()
      vim.cmd("normal! " .. vim.keycode("<C-w>12J"))
      vim.cmd("2wincmd J")
    end)]],
    },
  }) do
    for _, equal in ipairs({ "", " vim.o.equalalways = false" }) do
      local keys, before = case[1], (case[2] or "") .. equal
      with_child(30, { below = true, before = before }, function(c)
        c.focus("input")
        c.lua("vim.notify = function(m) said = m end")
        local was = c.state()
        local s, what = c.keys(keys), keys .. " " .. before
        T.eq({ s.layout, s.size, s.box, s.fits }, { was.layout, was.size, was.box, true }, what)
        T.eq({ s.boxes, s.floats, s.cur, s.top }, { 1, 1, "box", was.top }, what)
        T.contains(c.lua("return said"), "chat not moved", what)
      end)
    end
  end
  -- from no key and no command line, as a timer or a plugin does it
  with_child(30, { below = true }, function(c)
    c.focus("input")
    c.lua("vim.notify = function(m) said = m end")
    local was = c.state()
    c.lua("vim.defer_fn(function() vim.cmd('12wincmd J') end, 10)")
    vim.wait(80)
    local s = c.state()
    T.eq({ s.layout, s.size, s.box, s.fits, s.cur }, { was.layout, was.size, was.box, true, "box" }, "a timer")
    T.contains(c.lua("return said"), "chat not moved", "a timer")
  end)
end)

T.it("recheck: T from the box opens the tab where it does from the history, whatever gives its count", function()
  for _, cmd in ipairs({
    ":wincmd T",
    ":1wincmd T",
    ":2wincmd T",
    ":execute printf('%dwincmd T', 1)",
    ":9wincmd T",
    ":lua vim.cmd('1wincmd T')",
  }) do
    local got = {}
    for _, where in ipairs({ "history", "input" }) do
      with_child(30, { below = true }, function(c)
        c.lua("vim.cmd('tabnew | tabnew | tabfirst | tabnext 2 | tabfirst')")
        c.focus(where)
        local s = c.keys(cmd .. "<CR>")
        got[where] = { c.lua("return vim.fn.tabpagenr()"), s.tabs, s.layout }
        T.eq({ s.valid, s.closed, s.boxes, s.same_tab, s.fits }, { true, 0, 1, true, true }, cmd .. ", " .. where)
      end)
    end
    T.eq(got.input, got.history, cmd)
  end
end)

T.it("F8: scroll keys in a following view keep their place, and a tab return keeps the topline", function()
  for _, k in ipairs({ "zt", "zz", "z<CR>", "3<C-e>" }) do
    with_child(30, { below = true }, function(c)
      c.focus("history")
      local before = c.state()
      seated(before, "open")
      local s = c.keys(k)
      T.ok(s.top > before.top, k .. ": undone, topline " .. s.top)
      T.ok(s.bottom, k .. ": the last line is not shown")
      T.eq(c.state().top, s.top, k)
    end)
  end
  for _, where in ipairs({ "input", "history" }) do
    for n = 3, 4 do
      with_child(n, { long = true }, function(c)
        c.focus(where)
        for _, keys in ipairs({ "<C-w>_", "<C-w>w", "<C-w>p" }) do
          c.keys(keys)
        end
        local before = c.state()
        seated(before, "open")
        c.keys(":tabnew<CR>")
        local s = c.keys(":tabclose<CR>")
        seated(s, where .. ", " .. n .. " turns")
        T.eq({ s.top, s.size }, { before.top, before.size }, where .. ", " .. n .. " turns")
      end)
    end
  end
end)

T.it("F8: a tab return seats a view that was repainted meanwhile, and leaves one that was scrolled up", function()
  with_child(4, { long = true }, function(c)
    c.focus("input")
    for _, keys in ipairs({ "<C-w>_", "<C-w>w", "<C-w>p" }) do
      c.keys(keys)
    end
    local before = c.state()
    c.keys(":tabnew<CR>")
    c.lua("h.set_header({ 'one', 'two', 'three' })")
    local s = c.keys(":tabclose<CR>")
    seated(s, "repainted")
    T.ok(s.top > before.top, "topline " .. s.top)
    c.focus("history")
    local up = c.keys("gg")
    c.focus("input")
    c.keys(":tabnew<CR>")
    T.eq(c.keys(":tabclose<CR>").top, up.top, "scrolled up")
    T.ok(not up.bottom)
    -- one that does not follow keeps what another tab's command made of it
    c.keys(":tabnew<CR>")
    c.lua("vim.api.nvim_win_call(h.win(), function() vim.fn.winrestview({ topline = 5, lnum = 5 }) end)")
    T.eq(c.keys(":tabclose<CR>").top, 5, "scrolled from another tab")
  end)
end)

T.it("F8: the view is at its bottom after <C-w>_, other windows and another tab", function()
  for _, where in ipairs({ "input", "history" }) do
    for n = 1, 4 do
      with_child(n, { long = true }, function(c)
        c.focus(where)
        local before = c.state()
        for _, keys in ipairs({ "<C-w>_", "<C-w>w", "<C-w>p", ":tabnew<CR>", ":tabclose<CR>" }) do
          c.keys(keys)
        end
        local s = c.state()
        T.eq({ s.size, s.top, s.under }, { before.size, before.top, before.under }, where .. ", " .. n .. " turns")
      end)
    end
  end
end)

-- 6. an error, or another Neovim, never shows at each key ---------------------

-- counts Obelus's messages; break_it(t, k): t[k] throws, until mend()
local COUNT = [[
  local mends = {}
  function break_it(t, k)
    local old = t[k]
    t[k] = function() error("boom") end
    mends[#mends + 1] = function() t[k] = old end
  end
  function mend()
    for _, f in ipairs(mends) do f() end
  end
  said = {}
  vim.notify = function(m) said[#said + 1] = m end
  vim.v.errmsg = ""
]]
-- (at most 20 keys; `broken`: what throws, as Lua)
for what, case in pairs({
  ["on_key, in the box"] = { "input", "l", "break_it(vim.fn, 'expand')", "window keys" },
  ["on_key, in another window"] = {
    "plan",
    "<Down>",
    "break_it(vim.fn, 'keytrans')",
    "typed window move",
  },
  ["CmdlineLeave"] = { "input", ":let g:x = 1<CR>", "break_it(vim.fn, 'getcmdline')", "window keys" },
  ["SafeState"] = { "input", "l", "break_it(require('obelus.config'), 'chat_key')", "window keys" },
  ["TextChangedI"] = { "input", "a", "break_it(vim.api, 'nvim_win_text_height')", "height" },
  ["WinScrolled"] = { "history", "<C-y>", "break_it(vim.fn, 'getwininfo')", "following the bottom" },
  ["WinResized"] = {
    "history",
    "<C-w>+",
    "break_it(require('obelus.thread'), 'build')",
    "after a resize",
  },
  ["the way back to the box"] = {
    "input",
    "<C-w>=",
    "break_it(require('obelus.thread'), 'build')",
    "window keys",
    "after a resize", -- then <C-w>= is Neovim's own in the box, and resizes
  },
  ["the way back to the box, at the next key"] = { -- (no event gives it back)
    "input",
    "<C-w>=",
    "vim.o.eventignore = 'CursorMoved,SafeState' break_it(require('obelus.thread'), 'build')",
    "window keys",
    "after a resize",
  },
  ["making the chat window current"] = {
    "input",
    "<C-w>r",
    [[
      local create = vim.api.nvim_create_autocmd
      vim.api.nvim_create_autocmd = function(e, ...)
        if type(e) == "table" and e[1] == "CursorMoved" then error("boom") end
        return create(e, ...)
      end
    ]],
    "window keys",
  },
}) do
  T.it("safe: an error in " .. what .. ": one message for each part, once, and later keys work", function()
    local where, key, broken, part, also = unpack(case, 1, 5)
    with_child(30, { below = true }, function(c)
      if where == "plan" then
        c.lua("vim.api.nvim_set_current_win(plan)")
      else
        c.focus(where)
      end
      if what:find("^the way back to the box") then
        c.keys("<C-w>=") -- (a second one resizes nothing)
      end
      c.state()
      c.lua(COUNT .. broken)
      if what == "TextChangedI" then
        c.send("i")
      end
      for _ = 1, 20 do
        c.send(key)
        vim.wait(8)
      end
      c.settle()
      local said = c.lua("return said")
      T.eq(#said, also and 2 or 1, vim.inspect(said))
      for n, m in ipairs(said) do
        T.contains(m, "obelus: off until Neovim restarts")
        T.contains(m, n == 1 and part or also)
        T.contains(m, "boom")
        T.ok(not m:find("\n"), m)
      end
      T.ok(not c.lua("return vim.fn.execute('messages')"):find("boom", 1, true), "an error of Neovim's too")
      local at = c.lua("return name(vim.api.nvim_get_current_win())")
      T.eq(at, where == "input" and "box" or where == "history" and "chat" or where, "the cursor")
      -- text, with what threw mended (the part stays off)
      c.lua("mend() vim.cmd.stopinsert() vim.api.nvim_set_current_win(box()) h.set_draft('') said = {}")
      c.settle()
      T.eq(c.keys("ihello<Esc>").text, "hello")
      T.eq(c.lua("return #said"), 0)
      T.eq(c.lua("return vim.on_key()"), 1, "its listener")
    end)
  end)
end

-- An update can make Neovim's core call another function. (With vim._on_key = nil
-- and the core as it is, Neovim 0.12.6 itself ends with a PANIC at the next key:
-- here, the core keeps its way in, and only Obelus finds another vim._on_key.)
local REAL = "local real, at_open = vim._on_key, require('obelus.api').open_chat "
for what, case in pairs({
  ["missing when the chat opens"] = {
    REAL
      .. "require('obelus.api').open_chat = function(o) vim._on_key = nil local h = at_open(o) vim._on_key = real return h end",
    "",
    "missing",
  },
  ["missing at a key"] = {
    "",
    "local real = vim._on_key local function core(...) vim._on_key = nil local r = real(...) vim._on_key = core return r end vim._on_key = core",
    "missing",
  },
  ["replaced by a wrapper"] = {
    "",
    "local real = vim._on_key vim._on_key = function(...) return real(...) end",
    "replaced",
  },
  ["not what calls the handlers"] = {
    "local on = vim.on_key vim.on_key = function(f, ...) if f then handler = f end return on(f, ...) end",
    [[
      local real = vim._on_key
      local function core(key, typed) vim._on_key = real handler(key, typed) vim._on_key = core end
      vim._on_key = core
    ]],
    "does not call",
  },
  ["called by other Lua code of Neovim's"] = {
    "",
    "local real = vim._on_key local function core(...) vim._on_key = real local r = real(...) vim._on_key = core return r end vim._on_key = core",
    "in another way",
  },
}) do
  T.it("safe: vim._on_key " .. what .. ": window keys are off, with one message, and all else works", function()
    local before, after, why = unpack(case)
    with_child(30, { below = true, before = COUNT .. " vim.o.eventignore = 'SafeState' " .. before }, function(c)
      c.focus("input")
      local was = c.state()
      c.lua(after)
      for _ = 1, 20 do
        c.send("l")
        vim.wait(8)
      end
      c.settle()
      local said = c.lua("return said")
      T.eq(#said, 1, vim.inspect(said))
      T.contains(said[1], "window keys and size commands in the reply box (vim._on_key ")
      T.contains(said[1], why)
      -- the keys are Neovim's own now: the chat window stays, and the box is put right
      for _, keys in ipairs({ "5<C-w>+", "<C-w>r", ":resize 12<CR>", "<C-w>H" }) do
        local s = c.keys(keys)
        T.eq(
          { s.layout, s.size, s.box, s.fits, s.boxes, s.cur },
          { was.layout, was.size, was.box, true, 1, "box" },
          keys
        )
      end
      T.eq(c.keys("ihello<Esc>").text, "hello")
      T.eq(c.lua("return #said"), 1)
    end)
  end)
end

T.it("safe: vim._on_key replaced is also seen while Neovim waits, with no key", function()
  with_child(2, { before = COUNT }, function(c)
    c.focus("input")
    c.state()
    c.lua("vim._on_key = (function(real) return function(...) return real(...) end end)(vim._on_key)")
    c.settle()
    T.eq(c.lua("return #said"), 1)
    T.contains(c.lua("return said[1]"), "vim._on_key was replaced")
  end)
end)

-- focusing the box throws once, on the way back from the chat window
local THROW_ONCE = [[
  local set = vim.api.nvim_set_current_win
  thrown = 0
  vim.api.nvim_set_current_win = function(w)
    if thrown == 0 and w == box() then
      thrown = 1
      error("boom")
    end
    return set(w)
  end
]]
for path, ignore in pairs({ CursorMoved = "", ["the next key"] = "CursorMoved", SafeState = "CursorMoved" }) do
  T.it(
    "safe: an error on the way back to the box (" .. path .. "): one message, and the text stays in the box",
    function()
      with_child(2, { below = true, before = COUNT, chat = { close_esc = false, close = false } }, function(c)
        c.focus("input")
        c.state()
        c.lua(THROW_ONCE .. ("vim.o.eventignore = %q"):format(ignore))
        if path == "SafeState" then -- (no key typed ahead)
          c.keys("<C-w>=")
          T.eq(c.state().cur, "box")
          c.keys("iSENTINEL<Esc>")
        else
          c.keys("<C-w>=iSENTINEL<Esc>")
        end
        c.keys("<C-w>=") -- (a second error would be a second message)
        local s = c.state()
        T.eq({ c.lua("return thrown"), s.text, s.cur, s.boxes }, { 1, "SENTINEL", "box", 1 })
        local said = c.lua("return said")
        T.eq(#said, 1, vim.inspect(said))
        T.contains(said[1], "obelus: off until Neovim restarts")
        T.contains(said[1], "boom")
        T.eq(c.lua("return vim.v.errmsg"), "")
      end)
    end
  )
end

T.it("safe: an error at the next key while the cursor is lent: one message, and the text stays in the box", function()
  with_child(2, { below = true, before = COUNT, chat = { close_esc = false, close = false } }, function(c)
    c.focus("input")
    c.state()
    c.lua([[
      local expand = vim.fn.expand
      thrown = 0
      vim.fn.expand = function(expr, ...)
        if thrown == 0 and expr == "<stack>" and vim.api.nvim_get_current_win() ~= box() then
          thrown = 1
          error("boom")
        end
        return expand(expr, ...)
      end
      vim.o.eventignore = "CursorMoved"
    ]])
    c.keys("<C-w>=iSENTINEL<Esc>")
    c.keys("aMORE<Esc>")
    local s = c.state()
    T.eq({ c.lua("return thrown"), s.text, s.cur, s.boxes }, { 1, "SENTINELMORE", "box", 1 })
    local said = c.lua("return said")
    T.eq(#said, 1, vim.inspect(said))
    T.contains(said[1], "obelus: off until Neovim restarts")
    T.contains(said[1], "boom")
    T.eq(c.lua("return vim.v.errmsg"), "")
  end)
end)

-- 7. the look and the reply box's rows ----------------------------------------

-- What the screen shows of the view: the text, bar and fill of answer 2 and of
-- the draft in the box, the box's title (border), and where the cursor is.
local function looks(c)
  local s = c.state()
  local col = c.lua("return vim.api.nvim_win_get_position(h.win())[2] + 1")
  local function at(text)
    local cell = c.lua("return find(...)", text, col)
    T.ok(cell ~= vim.NIL, text .. ": not on the screen")
    return cell
  end
  local text, draft, title = at("invented answer 2"), at("draft text"), at("reply")
  return {
    text = c.colours(text),
    bar = c.colours({ text[1], col }),
    box = c.colours(draft),
    title = c.colours(title),
    cur = s.cur,
    mode = s.mode,
    draft = s.text,
  }
end

local function filled(l, want, what)
  for _, k in ipairs({ "text", "box", "title" }) do
    if want then
      T.ok(l[k][2] ~= nil, what .. ": " .. k .. " has no fill")
    else
      T.is_nil(l[k][2], what .. ": " .. k .. " has a fill")
    end
  end
end

T.it(
  "look: gl in the history and in the box switches the view's look; text, bar and border keep their colours",
  function()
    with_child(2, { open = { look = "plain" } }, function(c)
      c.lua("h.set_draft('draft text')")
      c.focus("history")
      local plain = looks(c)
      filled(plain, false, "plain")
      T.ok(plain.bar[1] ~= nil and plain.title[1] ~= nil, "the bar or the border lost its colour")
      c.keys("gl")
      local bubbles = looks(c)
      filled(bubbles, true, "gl in the history")
      for _, k in ipairs({ "text", "bar", "box", "title" }) do
        T.eq(bubbles[k][1], plain[k][1], k .. ": the colour changed with the look")
      end
      T.eq({ bubbles.cur, bubbles.draft }, { "chat", "draft text" })
      c.focus("input")
      c.keys("gl")
      local again = looks(c)
      filled(again, false, "gl in the box")
      T.eq({ again.cur, again.mode, again.draft }, { "box", "n", "draft text" })
      T.eq(c.keys("gl").cur, "box")
      filled(looks(c), true, "gl in the box again")
    end)
  end
)

T.it(
  "look: the default is bubbles; with the session's plain look on no view has a fill; plain wins either way",
  function()
    with_child(2, {}, function(c)
      c.lua("h.set_draft('draft text') said = {} vim.notify = function(m) said[#said + 1] = m end")
      c.focus("history")
      filled(looks(c), true, "the default")
      c.keys(":ObelusTransparent on<CR>")
      filled(looks(c), false, "bubbles, session plain")
      c.keys("gl")
      filled(looks(c), false, "plain, session plain")
      c.keys(":ObelusTransparent off<CR>")
      filled(looks(c), false, "plain, session off")
      c.keys(":ObelusTransparent on<CR>")
      c.keys("gl")
      filled(looks(c), false, "bubbles again, session plain")
      T.contains(c.lua("return said[#said]"), "chat look bubbles (the plain look of the session is on")
      c.keys(":ObelusTransparent off<CR>")
      filled(looks(c), true, "bubbles, session off")
    end)
  end
)

T.it("look: keys.chat.look rebinds the key or removes it; the hint footer lists it", function()
  with_child(2, { chat = { look = "<F4>" }, open = { look = "plain" } }, function(c)
    c.lua("h.set_draft('draft text')")
    c.focus("history")
    c.keys("gl")
    filled(looks(c), false, "gl, rebound")
    c.keys("<F4>")
    filled(looks(c), true, "<F4>")
    c.lua("require('obelus').toggle_hints() require('obelus.chatview').refresh()")
    c.settle()
    T.ok(c.lua("return find('<F4> look') ~= nil"), "the footer does not list <F4> look")
  end)
  with_child(2, { chat = { look = false }, open = { look = "plain" } }, function(c)
    c.lua("h.set_draft('draft text')")
    c.focus("history")
    c.keys("gl")
    filled(looks(c), false, "removed")
    c.lua("require('obelus').toggle_hints() require('obelus.chatview').refresh()")
    c.settle()
    T.ok(c.lua("return find('bottom') ~= nil"), "no footer")
    T.ok(not c.lua("return find('look') ~= nil"), "the footer lists a removed key")
  end)
  with_child(2, {}, function(c)
    c.lua("require('obelus').toggle_hints() require('obelus.chatview').refresh()")
    c.settle()
    T.ok(c.lua("return find('gl look') ~= nil"), "the footer does not list gl look")
  end)
end)

-- The look key and the user's own maps. `mine` is the user's map: it counts
-- its runs. Each case types `keys` in the history and then in the box of a
-- plain view, and wants the user's map to run `hits` times, the view's look
-- after (read from its windows), and the look hint in the footer (or none).
local MINE = "hits = 0 function mine() hits = hits + 1 end "
local GL = MINE .. "vim.keymap.set('n', 'gl', mine) "
local FT = "vim.api.nvim_create_autocmd('FileType', { callback = function(a) "
  .. "vim.keymap.set('n', 'gl', mine, { buffer = a.buf }) end }) "
local MAP_CASES = {
  { "a global map of gl made before Obelus loads", before = GL, hits = 2, look = "plain" },
  { "a global map of gl made after the view opened", after = GL, hits = 2, look = "plain" },
  { "a FileType map of gl in the view's buffers, made before its own", before = MINE .. FT, hits = 2, look = "plain" },
  {
    "a map of gl in the view's buffers, made after its own",
    after = MINE .. "for _, b in pairs(h.bufs()) do vim.keymap.set('n', 'gl', mine, { buffer = b }) end",
    hits = 2,
    look = "plain",
  },
  {
    "keys.chat.look set to a key that the user maps",
    chat = { look = "<F5>" },
    before = MINE .. "vim.keymap.set('n', '<F5>', mine)",
    keys = "<F5>",
    hits = 2,
    look = "plain",
  },
  {
    "a global map that starts with gl",
    before = MINE .. "vim.keymap.set('n', 'gla', mine)",
    keys = "gla",
    hits = 2,
    look = "plain",
  },
  { "keys.chat.look = false", chat = { look = false }, hits = 0, look = "plain" },
  {
    "a custom key free, gl the user's",
    chat = { look = "<F4>" },
    before = GL,
    keys = "gl<F4>",
    hits = 2,
    look = "plain",
    hint = "<F4> look",
  },
}
for _, case in ipairs(MAP_CASES) do
  T.it(
    "look key: " .. case[1] .. ": the user's map runs; the footer lists only a mapped key; the API still switches",
    function()
      with_child(2, { before = case.before, chat = case.chat, open = { look = "plain" } }, function(c)
        c.lua([[
        h.set_draft('draft text')
        require('obelus').toggle_hints()
        function look()
          local plain = require('obelus.thread').PLAIN_NS
          local a, b = vim.api.nvim_get_hl_ns({ winid = h.win() }), vim.api.nvim_get_hl_ns({ winid = box() })
          local l = a == plain and 'plain' or 'bubbles'
          return l == (b == require('obelus.thread').PLAIN_BOX_NS and 'plain' or 'bubbles') and l or 'mixed'
        end
        function footer()
          require('obelus.chatview').refresh()
          vim.cmd('redraw')
          local f = vim.api.nvim_win_get_config(box()).footer
          local t = {}
          for _, p in ipairs(type(f) == 'table' and f or {}) do t[#t + 1] = p[1] end
          return table.concat(t)
        end
      ]])
        if case.after then
          c.lua(case.after)
        end
        for _, where in ipairs({ "history", "input" }) do
          c.focus(where)
          c.keys(case.keys or "gl")
        end
        local got = c.lua("return { hits = hits or 0, look = look(), footer = footer() }")
        T.eq({ got.hits, got.look }, { case.hits, case.look }, "the user's map runs, the look stays")
        T.contains(got.footer, "bottom", "the footer")
        if case.hint then
          T.contains(got.footer, case.hint, "the footer lists the key")
        else
          T.ok(not got.footer:find("look", 1, true), "the footer lists a key that is not ours: " .. got.footer)
        end
        local api = c.lua(
          "local a = h.set_look('bubbles') local la = look() local b = h.set_look() return { a, la, b, look(), h.look() }"
        )
        T.eq(api, { "bubbles", "bubbles", "plain", "plain", "plain" }, "set_look")
      end)
    end
  )
end

-- The look key never stands between the user and a map of theirs: a map
-- with a string right side counts as one, and a map made later gets the key
-- as typed, with its count, register and the keys after it.
local HIT = [[<Cmd>let g:hit = get(g:, 'hit', 0) + 1<CR>]]
for _, timing in ipairs({ "before", "after" }) do
  for _, scope in ipairs({ "global", "buffer" }) do
    for _, where in ipairs({ "history", "input" }) do
      T.it(
        ("look key: a %s map of gl with a string right side, made %s, in the %s"):format(scope, timing, where),
        function()
          local set = scope == "global" and ("vim.keymap.set('n', 'gl', %q)"):format(HIT)
            or (
              "vim.api.nvim_create_autocmd('FileType', { pattern = { 'markdown', 'obelus_reply' }, "
              .. "callback = function(a) vim.keymap.set('n', 'gl', %q, { buffer = a.buf }) end })"
            ):format(HIT)
          with_child(2, { before = timing == "before" and set or nil }, function(c)
            c.focus(where)
            if timing == "after" then
              c.lua(scope == "global" and set or ("vim.keymap.set('n', 'gl', %q, { buffer = 0 })"):format(HIT))
            end
            c.keys("gl")
            T.eq(c.lua("return vim.g.hit or 0"), 1, "the user's map did not run")
          end)
        end
      )
    end
  end
end

local LATE = {
  {
    "a callback gets the count and register",
    map = "vim.keymap.set('n', 'gl', function() vim.g.seen = { vim.v.count, vim.v.count1, vim.v.register } end)",
    keys = '"a3gl',
    read = "return vim.g.seen",
    want = { 3, 3, "a" },
  },
  {
    "an <expr> map gets the count",
    map = "vim.keymap.set('n', 'gl', function() vim.g.seen = { vim.v.count, vim.v.count1 } return 'j' end, { expr = true })",
    keys = "3gl",
    read = "return vim.g.seen",
    want = { 3, 3 },
  },
  {
    "an <expr> map to g@ takes the motion typed after it",
    map = "vim.g.ops = 0 _G.look_op = function() vim.g.ops = vim.g.ops + 1 end "
      .. "vim.go.operatorfunc = 'v:lua.look_op' vim.keymap.set('n', 'gl', function() return 'g@' end, { expr = true })",
    keys = "glj",
    read = "return { vim.g.ops, vim.api.nvim_get_mode().mode }",
    want = { 1, "n" },
  },
  {
    "an operator-pending map of gl is not ours to touch",
    ours = 1, -- the view's normal-mode gl stays
    map = "vim.keymap.set('o', 'gl', function() vim.g.seen = true return 'w' end, { expr = true })",
    keys = "dgl",
    read = "return vim.g.seen",
    want = true,
  },
  {
    "a map made by keys typed ahead of gl gets it as typed",
    ahead = true,
    map = "<Cmd>lua vim.keymap.set('n', 'gl', function() vim.g.seen = { vim.v.count, vim.v.register } end)<CR>",
    keys = '"b2gl',
    read = "return vim.g.seen",
    want = { 2, "b" },
  },
  {
    "an <expr> map to g@ made by keys typed ahead of gl takes the motion after it",
    ahead = true,
    map = "<Cmd>lua vim.g.ops = 0 _G.look_op = function() vim.g.ops = vim.g.ops + 1 end "
      .. "vim.go.operatorfunc = 'v:lua.look_op' vim.keymap.set('n', 'gl', function() return 'g@' end, { expr = true })<CR>",
    keys = "glj",
    read = "return { vim.g.ops, vim.api.nvim_get_mode().mode }",
    want = { 1, "n" },
  },
}
for _, case in ipairs(LATE) do
  for _, where in ipairs({ "history", "input" }) do
    T.it(("look key: made after the view opened, %s, in the %s"):format(case[1], where), function()
      with_child(8, { long = true }, function(c)
        c.lua("h.set_draft('one two\\nthree four\\nfive\\nsix')")
        c.focus(where)
        c.keys("gg0")
        if case.ahead then
          c.keys(case.map .. case.keys) -- in one input: no wait between them
        else
          c.lua(case.map)
          c.settle()
          T.eq(
            c.lua("return vim.fn.maparg('gl', 'n', false, true).buffer"),
            case.ours or 0,
            "the view's own map is still there before the key: Obelus would stand between"
          )
          c.keys(case.keys)
        end
        T.eq(c.lua(case.read), case.want, "the user's map")
      end)
    end)
  end
end

-- The look key of the view's own takes the count and register typed before
-- it, as a command does: none of them goes on to the next command. Each case:
-- the keys after `gg0`, and what the line, the line count or the registers
-- are then. (The history takes no edits: there yy shows what dd would.)
local OWN_COUNT = {
  { "a count, then j", keys = "3glj", read = "return vim.fn.line('.')", want = 2 },
  { "a count, then k", keys = "G3glk", read = "return vim.fn.line('$') - vim.fn.line('.')", want = 1 },
  {
    "a count, then dd (the box) or yy (the history)",
    keys = { input = "3gldd", history = "3glyy" },
    read = { input = "return vim.fn.line('$')", history = "return #vim.fn.getreg('\"', 1, true)" },
    want = { input = 5, history = 1 },
  },
  {
    "a register, then yy",
    keys = '"aglyy',
    read = "return { vim.fn.getreg('a'), #vim.fn.getreg('\"', 1, true) }",
    want = { "", 1 },
  },
  {
    "a register and a count, then yy",
    keys = '"a3glyy',
    read = "return { vim.fn.getreg('a'), #vim.fn.getreg('\"', 1, true) }",
    want = { "", 1 },
  },
}
for _, case in ipairs(OWN_COUNT) do
  for _, where in ipairs({ "history", "input" }) do
    T.it(
      ("look key of the view: %s, in the %s: the look switches once, nothing goes on"):format(case[1], where),
      function()
        with_child(8, { long = true }, function(c)
          c.lua("h.set_draft('one\\ntwo\\nthree\\nfour\\nfive\\nsix') vim.fn.setreg('a', '') vim.fn.setreg('\"', '')")
          c.focus(where)
          c.keys("gg0")
          local pick = function(x)
            return type(x) == "table" and x[where] or x
          end
          c.keys(pick(case.keys))
          T.eq(c.lua("return h.look()"), "plain", "the look did not switch once")
          T.eq(c.lua(pick(case.read)), pick(case.want), "the count or register went on")
          T.eq(c.lua("return vim.api.nvim_get_mode().mode"), "n")
        end)
      end
    )
  end
end

T.it(
  "box_rows: typed lines grow the one-row box until the history would drop under 10 rows; then it scrolls",
  function()
    with_child(8, { stack = true, long = true, open = { box_rows = { min = 1, max = 10, history = 10 } } }, function(c)
      c.lua("vim.api.nvim_win_set_height(win, 17)") -- 16 rows under the winbar
      c.focus("input")
      local s = c.state()
      T.eq(s.box[2], 1, "empty")
      seated(s, "empty")
      s = c.keys("ione<CR>two")
      T.eq(s.box[2], 2)
      seated(s, "two lines")
      for i, rows in ipairs({ 3, 4, 4, 4 }) do
        s = c.keys("<CR>line " .. i + 2)
        T.eq(s.box[2], rows, (i + 2) .. " lines")
        seated(s, (i + 2) .. " lines")
      end
      T.eq(c.lua("return vim.fn.line('w$', box())"), 6, "the last line typed is not shown")
      T.eq(c.lua("return vim.fn.getwininfo(h.win())[1].height") - s.box[2] - 2, 10, "history rows")
      s = c.keys("<Esc>")
      c.lua("vim.api.nvim_win_set_height(win, 30)")
      s = c.state()
      T.eq(s.box[2], 6, "the window grew: the box shows all six lines")
      seated(s, "grown")
      c.focus("input")
      s = c.keys("ggdG")
      T.eq(s.box[2], 1, "emptied")
    end)
  end
)

T.it(
  "follow: a narrow chat shrunk to its bar and reply box while a pane is open over it, then given its rows back",
  function()
    for _, where in ipairs({ "input", "history" }) do
      with_child(
        8,
        { stack = true, long = true, open = { box_rows = { min = 1, max = 10, history = 10 } } },
        function(c)
          c.lua("vim.api.nvim_win_set_height(win, 16)")
          c.focus(where)
          seated(c.state(), "open")
          -- a quiz pane opens between the plan and the chat; the chat keeps its bar
          -- and the box; an answer comes while it is that short
          c.lua([[
        vim.api.nvim_set_current_win(win)
        vim.cmd("aboveleft new")
        quiz = vim.api.nvim_get_current_win()
        vim.api.nvim_win_set_height(win, 4)
        h.send("the quiz") sends[1]({ type = "start" })
        for i = 1, 12 do sends[1]({ type = "delta", text = "quiz line " .. i .. "\n\n" }) end
        sends[1]({ type = "done" })
      ]])
          local s = c.state()
          T.eq(s.size.chat[2], 4)
          T.ok(s.bottom, where .. ": short, the last line is not shown")
          c.lua("vim.api.nvim_win_close(quiz, true) vim.api.nvim_win_set_height(win, 16)")
          seated(c.state(), where .. ": given its rows back")
          c.lua("vim.api.nvim_win_set_height(win, 2)")
          c.lua("vim.api.nvim_win_set_height(win, 20)")
          seated(c.state(), where .. ": 2 rows, then 20")
        end
      )
    end
  end
)
