-- A chat view (obelus.chatview) and the keys that size and move windows: a
-- child Neovim with a UI attached, real keys and a real mouse. An invented
-- backend ("talk"); no CLI, no network.
T.describe("chatview windows")

local repo = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

-- In the child. `n` question and answer turns; opts: below (a split under the
-- chat), float (the caller's window is a float), chat (keys.chat), before
-- (Lua run first), long (answers of ten lines: where a short window leaves the
-- history's view then depends on the last answer).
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
    vim.cmd("rightbelow vsplit")
    win = vim.api.nvim_get_current_win()
    if opts.below then
      vim.cmd("belowright new")
      below = vim.api.nvim_get_current_win()
      vim.api.nvim_set_current_win(win)
    end
  end
  h = api.open_chat({
    backend = "talk",
    id = "s1",
    win = win,
    title = "chat",
    on_close = function(_, reason)
      closed[#closed + 1] = reason
    end,
  })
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
    "function() vim.cmd('resize +2') end",
    "function() vim.cmd('vertical resize -9') end",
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

T.it("sizes: a Lua map still works after the chat changed size under a box that did not move", function()
  local opts = { below = true, before = "vim.keymap.set('n', '<F5>', function() vim.cmd('resize +2') end)" }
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

T.it("moves: the maps follow keys.chat.wincmd and give way to the user's own <C-w> maps", function()
  local READ = [[
    local t = {}
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(h.bufs().input, "n")) do
      if m.desc == "obelus: window command on the chat window" then
        t[#t + 1] = m.lhs
      end
    end
    table.sort(t)
    return t
  ]]
  local all
  with_child(2, nil, function(c)
    all = c.lua(READ)
    T.eq(#all, 11)
    local in_history = c.lua([[
      return vim.iter(vim.api.nvim_buf_get_keymap(h.bufs().history, "n")):any(function(m)
        return m.lhs:find("^<C%-W>") ~= nil
      end)
    ]])
    T.eq(in_history, false, "the history has <C-w> maps")
  end)
  with_child(2, { chat = { wincmd = false } }, function(c)
    T.eq(c.lua(READ), {})
  end)
  with_child(2, { chat = { wincmd = "<Space>w" } }, function(c)
    T.eq(#c.lua(READ), 11)
    c.focus("input")
    T.eq(c.keys("<Space>wH").layout, "row(chat,plan)")
  end)
  -- a map on the prefix itself: none of ours, so no wait for a second key
  with_child(2, { before = "vim.keymap.set('n', '<C-w>', '<Nop>')" }, function(c)
    T.eq(c.lua(READ), {})
  end)
  -- a map on one of the keys, and one that only starts with it
  with_child(2, {
    before = "vim.keymap.set('n', '<C-w>x', function() hit = 'x' end) vim.keymap.set('n', '<C-w>rr', function() hit = 'rr' end)",
  }, function(c)
    T.eq(#c.lua(READ), 9)
    c.focus("input")
    c.keys("<C-w>x")
    T.eq(c.lua("return hit"), "x")
    c.keys("<C-w>rr")
    T.eq(c.lua("return hit"), "rr")
  end)
  -- one made after the chat opened counts from the next time the box is entered
  with_child(2, nil, function(c)
    c.lua("vim.keymap.set('n', '<C-w>H', function() hit = 'H' end)")
    c.focus("history")
    c.focus("input")
    T.eq(c.keys("<C-w>H").layout, "row(plan,chat)")
    T.eq(c.lua("return hit"), "H")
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
