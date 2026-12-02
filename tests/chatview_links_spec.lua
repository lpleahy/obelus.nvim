-- Links in a chat view (obelus.chatview): a Markdown link shows its title, the
-- address is behind keys.chat.open_link (gx), and copying gives the address
-- back. Invented data; vim.ui.open is replaced, so nothing opens. No CLI, no
-- network.
T.describe("chatview links")

local api = require("obelus.api")

local repo = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

local URL1 = "https://example.invalid/blog/search-on-the-answer-not-the-array"
local URL2 = "https://example.invalid/reading/binary-search"
local URL3 = "https://example.invalid/a"
local URL4 = "https://example.invalid/b"
local REPLY = table.concat({
  "Read [Search on the answer, not the array](" .. URL1 .. ") before the quiz.",
  "",
  "1. read: [Binary search, the long introduction to invariants](" .. URL2 .. ") today",
  "- [first](" .. URL3 .. ") and **[second](" .. URL4 .. ")** for later",
}, "\n")

-- In the caller (and the child): an invented backend "talk" whose chat s1 has
-- one question and `reply` as its answer.
local BACKEND = [==[
  local reply = ...
  local api_ = require("obelus.api")
  for _, name in ipairs(api_.backends()) do
    api_.unregister_backend(name)
  end
  api_.register_backend({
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
        return {
          id = id,
          turns = {
            { author = "you", text = "where do I start?", turn_id = "u1" },
            { author = "agent", text = reply },
          },
        }
      end,
    },
    transport = {
      send = function()
        return function() end
      end,
    },
  })
]==]

local function backend(reply)
  load(BACKEND)(reply)
end

local function open(width, opts)
  vim.cmd("silent! only")
  vim.cmd("enew")
  vim.cmd("rightbelow vsplit")
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_width(win, width)
  local h = api.open_chat(vim.tbl_extend("force", { backend = "talk", id = "s1", win = win }, opts or {}))
  assert(h, "no handle")
  return h
end

local function rows(h)
  return vim.api.nvim_buf_get_lines(h.bufs().history, 0, -1, false)
end

-- the text of every obelus_panel extmark with hl group `hl`, in buffer order
local function marked(h, hl)
  local buf = h.bufs().history
  local ns = vim.api.nvim_get_namespaces()["obelus_panel"]
  local out = {}
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
    local d = m[4] or {}
    if d.hl_group == hl and d.end_row == m[2] then
      out[#out + 1] = vim.api.nvim_buf_get_text(buf, m[2], m[3], m[2], d.end_col, {})[1]
    end
  end
  return out
end

local function with_view(width, fn, opts, reply)
  local ctx = T.fresh(opts)
  backend(reply or REPLY)
  local h = open(width)
  local ok, err = pcall(fn, h, ctx)
  pcall(h.close)
  for _, name in ipairs(api.backends()) do
    api.unregister_backend(name)
  end
  vim.cmd("silent! only")
  vim.cmd("enew")
  if not ok then
    error(err, 0)
  end
end

-- 1. what shows -----------------------------------------------------------------

for _, width in ipairs({ 40, 60, 100 }) do
  T.it(("a reply's links show their titles at %d columns, wrapped by them; no Markdown"):format(width), function()
    with_view(width, function(h)
      local text = table.concat(rows(h), "\n")
      T.ok(not text:find("](", 1, true), "Markdown of a link shows:\n" .. text)
      T.ok(not text:find("[Search", 1, true) and not text:find("example.invalid", 1, true), "a link shows:\n" .. text)
      local joined = table.concat(vim.tbl_map(vim.trim, rows(h)), " ")
      T.contains(joined, "Read Search on the answer, not the array before the quiz.")
      T.contains(joined, "read: Binary search, the long introduction to invariants today")
      T.contains(joined, "• first and second for later")
      for _, l in ipairs(rows(h)) do
        T.ok(vim.fn.strdisplaywidth(l) <= width - 3, ("a row is wider than the view (%d): %s"):format(width, l))
      end
      -- every word of a title is styled as a link, also on its next row
      local words = table.concat(marked(h, "ObelusReplyLink"), " ")
      for _, w in ipairs({ "Search", "array", "Binary", "invariants", "first", "second" }) do
        T.contains(words, w)
      end
      T.ok(not words:find("Read", 1, true) and not words:find("quiz", 1, true), "text beside a link is styled")
    end)
  end)
end

T.it("a numbered item with a link keeps its hanging indent; the bullet's text lines up", function()
  with_view(40, function(h)
    local r = rows(h)
    local at
    for i, l in ipairs(r) do
      at = at or (l:find("1. read:", 1, true) and i)
    end
    T.ok(at, "no numbered row")
    T.ok(r[at + 1]:match("^   %S"), "the next row is not under the item's text: " .. r[at + 1])
  end)
end)

T.it("a line with no link renders as before (the same rows as without link_titles)", function()
  local plain = "The input where the answer is **known** without recursing, a longer line that wraps twice here."
  local thread = require("obelus.thread")
  T.fresh()
  local c = { id = "x", comment = "", turns = { { author = "agent", text = plain } } }
  local function texts(opts)
    local out = {}
    for _, e in ipairs(require("obelus.panel")._rows_to_chat(thread.build(c, 30, opts), {})) do
      out[#out + 1] = e.text
    end
    return out
  end
  T.eq(texts({ markdown = true, link_titles = true }), texts({ markdown = true }))
end)

T.it("Obelus's own views keep their wrap: without link_titles a link line is wrapped as before", function()
  local thread = require("obelus.thread")
  T.fresh()
  local c = { id = "x", comment = "", turns = { { author = "agent", text = REPLY } } }
  local a = require("obelus.panel")._rows_to_chat(thread.build(c, 40, { markdown = true }), {})
  local text = table.concat(
    vim.tbl_map(function(e)
      return e.text
    end, a),
    "\n"
  )
  T.contains(text, "[Search") -- the long link still breaks into Markdown there (not changed by this part)
end)

T.it("the plain look of the session (:ObelusTransparent): titles keep the link colour and no fill", function()
  with_view(60, function(h)
    vim.cmd("ObelusTransparent on")
    require("obelus.chatview").refresh()
    local words = table.concat(marked(h, "ObelusReplyLink"), " ")
    T.contains(words, "Search")
    local hl = vim.api.nvim_get_hl(0, { name = "ObelusReplyLink", link = false })
    T.ok(hl.fg ~= nil and hl.underline == true, "the link lost its colour or underline")
    T.is_nil(hl.bg, "a link has a fill in the plain look")
    vim.cmd("ObelusTransparent off")
    hl = vim.api.nvim_get_hl(0, { name = "ObelusReplyLink", link = false })
    T.ok(hl.fg ~= nil and hl.underline == true, "the link lost its colour or underline")
  end)
end)

T.it("keys.chat.open_link: gx by default on the conversation only; a string rebinds it, false drops it", function()
  local function maps(buf)
    local out = {}
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
      out[m.lhs] = true
    end
    return out
  end
  with_view(60, function(h)
    T.ok(maps(h.bufs().history).gx, "gx is not mapped on the conversation")
    T.ok(not maps(h.bufs().input).gx, "gx is mapped on the reply box")
  end)
  with_view(60, function(h)
    T.ok(maps(h.bufs().history)[" o"] and not maps(h.bufs().history).gx, "open_link not rebound")
  end, { keys = { chat = { open_link = "<Space>o" } } })
  with_view(60, function(h)
    T.ok(not maps(h.bufs().history).gx, "open_link = false still maps gx")
  end, { keys = { chat = { open_link = false } } })
end)

T.it("the hint footer lists gx link while the conversation shows a link (<prefix>? or :ObelusHints)", function()
  local function footer(h)
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_buf(w) == h.bufs().input then
        local f = vim.api.nvim_win_get_config(w).footer
        return type(f) == "table" and table.concat(vim.tbl_map(function(s)
          return s[1]
        end, f)) or tostring(f or "")
      end
    end
    return ""
  end
  local function hints(fn)
    return function(h)
      vim.cmd("ObelusHints")
      require("obelus.chatview").refresh()
      local ok, err = pcall(fn, h)
      vim.cmd("ObelusHints")
      if not ok then
        error(err, 0)
      end
    end
  end
  with_view(
    60,
    hints(function(h)
      T.contains(footer(h), "gx link")
      T.contains(footer(h), "gl look") -- A1's entry stays, before it
      T.ok(footer(h):find("gl look", 1, true) < footer(h):find("gx link", 1, true), "not after the look key")
    end)
  )
  with_view(
    60,
    hints(function(h)
      T.contains(footer(h), "bottom")
      T.ok(not footer(h):find("link", 1, true), "listed with no link: " .. footer(h))
    end),
    nil,
    "No link here, only **text**."
  )
  with_view(
    60,
    hints(function(h)
      T.contains(footer(h), "<Space>o link")
    end),
    { keys = { chat = { open_link = "<Space>o" } } }
  )
  with_view(
    60,
    hints(function(h)
      T.contains(footer(h), "bottom")
      T.ok(not footer(h):find("link", 1, true), "listed when dropped: " .. footer(h))
    end),
    { keys = { chat = { open_link = false } } }
  )
  with_view(60, function(h)
    T.ok(not footer(h):find("link", 1, true), "listed with hints off")
  end)
end)

-- 2. keys, in a child Neovim with a UI attached -----------------------------------

local PREAMBLE = [==[
  local root, reply, backend = ...
  vim.o.swapfile = false
  require("obelus").setup({ root = root, persist = { backend = "data", auto = false } })
  opened = {}
  vim.ui.open = function(url)
    opened[#opened + 1] = url
    return nil, nil
  end
  load(backend)(reply)
  vim.cmd("rightbelow vsplit")
  win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_width(win, 40)
  h = require("obelus.api").open_chat({ backend = "talk", id = "s1", win = win, focus = "history" })
  function find(text) -- the history row and byte column of `text`
    for i, l in ipairs(vim.api.nvim_buf_get_lines(h.bufs().history, 0, -1, false)) do
      local c = l:find(text, 1, true)
      if c then
        return { i, c - 1 }
      end
    end
  end
  function at(text, more)
    local p = find(text)
    vim.api.nvim_win_set_cursor(win, { p[1], p[2] + (more or 0) })
  end
]==]

local function with_child(fn)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local child = dofile(repo .. "/tests/ui/rpc.lua").spawn({
    cmd = { vim.v.progpath, "--embed", "-n", "-i", "NONE", "-u", "NONE", "--noplugin" },
    cwd = dir,
  })
  local ok, err = pcall(function()
    child:request("nvim_ui_attach", { 100, 30, { rgb = true, ext_linegrid = true } })
    child:lua(
      "dofile(...)('chatview_links_spec ui child') vim.opt.rtp:prepend((select(2, ...)))",
      repo .. "/tests/xdg_guard.lua",
      repo
    )
    child:lua(PREAMBLE, dir, REPLY, BACKEND)
    local c = {}
    function c.lua(...)
      return child:lua(...)
    end
    function c.keys(k)
      child:request("nvim_input", { k })
      child:lua("settled = false vim.schedule(function() vim.schedule(function() settled = true end) end)")
      T.ok(
        vim.wait(5000, function()
          return child:lua("return settled and vim.fn.getchar(1) == 0")
        end, 5),
        "the child did not settle"
      )
    end
    fn(c)
  end)
  child:close()
  vim.fn.delete(dir, "rf")
  if not ok then
    error(err, 0)
  end
end

T.it("gx on a title opens its address; on the row elsewhere, the row's first link; no link: a message", function()
  with_child(function(c)
    c.lua("at('answer,')")
    c.keys("gx")
    T.eq(c.lua("return opened"), { URL1 })
    -- the second row of the wrapped title
    c.lua("at('array')")
    c.keys("gx")
    T.eq(c.lua("return opened")[2], URL1)
    c.lua("at('second')")
    c.keys("gx")
    T.eq(c.lua("return opened")[3], URL4)
    c.lua("at('for later')")
    c.keys("gx")
    T.eq(c.lua("return opened")[4], URL3, "not the row's first link")
    c.lua("at('where do I start?')")
    c.keys("gx")
    T.eq(#c.lua("return opened"), 4)
    T.contains(c.lua("return vim.fn.execute('messages')"), "obelus: no link on this row")
    T.contains(c.lua("return vim.fn.execute('messages')"), "obelus: opening " .. URL4)
  end)
end)

T.it("yy, V over a wrapped title, yiw and a yank to a named register give the address back", function()
  with_child(function(c)
    -- the whole reply, linewise: the Markdown links again (a wrapped title spans rows)
    c.lua("at('Read')")
    c.keys("y}")
    local got = c.lua("return vim.fn.getreg('\"')")
    local flat = got:gsub("\n", " ")
    T.contains(flat, "[Search on the answer, not the array](" .. URL1 .. ")")
    T.contains(c.lua("return vim.fn.getreg('0')"), "](" .. URL1 .. ")")
    -- one row of a numbered item
    c.lua("at('first')")
    c.keys('"ayy')
    T.contains(c.lua("return vim.fn.getreg('a')"), "[first](" .. URL3 .. ") and [second](" .. URL4 .. ")")
    -- a word of a title, charwise
    c.lua("at('Binary')")
    c.keys("yiw")
    T.eq(c.lua("return vim.fn.getreg('\"')"), "[Binary](" .. URL2 .. ")")
    -- a charwise yank of text beside a link changes nothing
    c.lua("at('Read')")
    c.keys("yiw")
    T.eq(c.lua("return vim.fn.getreg('\"')"), "Read")
    -- the buffer itself is unchanged: titles only
    T.ok(
      not c.lua("return table.concat(vim.api.nvim_buf_get_lines(h.bufs().history, 0, -1, false))"):find("](", 1, true)
    )
  end)
end)

-- 3. with markview and render-markdown loaded -------------------------------------

local has_mv, has_rm = pcall(require, "markview"), pcall(require, "render-markdown")

T.it_when(
  has_mv and has_rm,
  "with markview and render-markdown set up: titles only, neither renders the view",
  function()
    with_view(60, function(h)
      require("markview").setup({})
      require("render-markdown").setup({})
      vim.api.nvim_exec_autocmds("FileType", { buffer = h.bufs().history, modeline = false })
      require("obelus.chatview").refresh()
      vim.cmd("redraw")
      local text = table.concat(rows(h), "\n")
      T.ok(not text:find("](", 1, true), "Markdown of a link shows:\n" .. text)
      T.contains(table.concat(marked(h, "ObelusReplyLink"), " "), "Search")
      for name, ns in pairs(vim.api.nvim_get_namespaces()) do
        local n = name:lower()
        if n:find("markview", 1, true) or n:find("render-markdown", 1, true) then
          T.eq(#vim.api.nvim_buf_get_extmarks(h.bufs().history, ns, 0, -1, {}), 0, name .. " renders the view")
        end
      end
    end)
  end
)
