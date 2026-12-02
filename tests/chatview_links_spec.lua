-- Links in a chat view (obelus.chatview): a Markdown link shows its title, the
-- address is in a url mark that Neovim's own gx opens (the view maps no gx),
-- and copying gives the address back. Invented data; vim.ui.open is replaced, so nothing opens. No CLI, no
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

T.it("no gx map on the conversation or the box; each title has a url mark with its address", function()
  with_view(60, function(h)
    for _, buf in ipairs({ h.bufs().history, h.bufs().input }) do
      for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
        T.ok(m.lhs ~= "gx", "gx is mapped in buffer " .. buf)
      end
    end
    local ns = vim.api.nvim_get_namespaces().obelus_chat_link_urls
    local got = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(h.bufs().history, ns, 0, -1, { details = true })) do
      local text = vim.api.nvim_buf_get_text(h.bufs().history, m[2], m[3], m[2], m[4].end_col, {})[1]
      got[#got + 1] = text .. " -> " .. m[4].url
    end
    T.contains(table.concat(got, "\n"), "first -> " .. URL3)
    T.contains(table.concat(got, "\n"), "second -> " .. URL4)
    T.ok(table.concat(got, "\n"):find("Binary[^\n]* %-> " .. vim.pesc(URL2)), "no mark on a wrapped title")
    for _, g in ipairs(got) do
      T.ok(not g:find("[", 1, true) and not g:find("](", 1, true), "a mark over Markdown: " .. g)
    end
  end)
end)

T.it(
  "the hint footer lists gx link (Neovim's gx) while the conversation shows a link (<prefix>? or :ObelusHints)",
  function()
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
        T.contains(footer(h), "gx link (Neovim's gx)")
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
    with_view(60, function(h)
      T.ok(not footer(h):find("link", 1, true), "listed with hints off")
    end)
  end
)

-- 2. keys, in a child Neovim with a UI attached -----------------------------------

local PREAMBLE = [==[
  local root, reply, backend, pre = ...
  vim.o.swapfile = false
  require("obelus").setup({ root = root, persist = { backend = "data", auto = false } })
  opened = {}
  vim.ui.open = function(url)
    opened[#opened + 1] = url
    return nil, nil
  end
  load(backend)(reply)
  if pre then -- the user's own setup before the chat opens (a global map, ...)
    load(pre)()
  end
  vim.cmd("rightbelow vsplit")
  win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_width(win, 40)
  h = require("obelus.api").open_chat({ backend = "talk", id = "s1", win = win, focus = "history", look = chat_look })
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

local function with_child(fn, reply, pre)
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
    child:lua(PREAMBLE, dir, reply or REPLY, BACKEND, pre)
    local c = {}
    function c.lua(...)
      return child:lua(...)
    end
    function c.keys(k)
      child:request("nvim_input", { k })
      c.settle()
    end
    function c.input(k) -- keys, without waiting for them
      child:request("nvim_input", { k })
    end
    -- Neovim's "Press ENTER" after a long error: seen (nvim_get_mode answers
    -- there, other calls wait), then answered with <CR>
    function c.press_enter()
      local seen = vim.wait(3000, function()
        return child:request("nvim_get_mode", {}).mode == "r"
      end, 20)
      T.ok(seen, "no Press ENTER prompt")
      child:request("nvim_input", { "<CR>" })
    end
    function c.settle()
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

T.it("Neovim's gx on a title opens its address, on each row of a wrapped one; elsewhere Neovim's gx as ever", function()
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
    c.lua("at('first')")
    c.keys("gx")
    T.eq(c.lua("return opened")[4], URL3)
    -- no link on the row: Neovim's own gx, on the file name under the cursor
    c.lua("at('where do I start?')")
    local cfile = c.lua("return vim.fn.expand('<cfile>')")
    c.keys("gx")
    T.eq(c.lua("return opened"), { URL1, URL1, URL4, URL3, cfile })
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

-- the user's gx: the view maps none, so the user's own is theirs ---------------------

-- In the child: has the conversation's buffer a gx map? Its url marks.
local NO_GX = [==[
  function buf_gx()
    return vim.api.nvim_buf_call(h.bufs().history, function()
      return vim.fn.maparg("gx", "n", false, true).buffer == 1
    end)
  end
]==]

local BARE = "https://example.invalid/bare/address"
local URL5 = "https://example.invalid/with space"
local URL6 = "https://example.invalid/quoted"
local URL7 = "https://example.invalid/wiki/Set_(mathematics)"
local REPLY2 = table.concat({
  "Plain words only.",
  "",
  BARE,
  "",
  "[angle](<" .. URL5 .. ">) one",
  "",
  "[quoted](" .. URL6 .. ' "A title") two',
  "",
  "[wiki](" .. URL7 .. ") three",
  "",
  "[esc](https://example.invalid/a\\)b) four",
  "",
  "[single](https://example.invalid/s 'Single') five",
  "",
  "[paren](https://example.invalid/p (Paren)) six",
  "",
  "[a\\]b](https://example.invalid/label) seven",
  "",
  '[open](https://example.invalid/x "no end) eight',
  "",
  "[half](https://example.invalid/u_(v) nine",
}, "\n")

T.it("no gx map in the conversation; Neovim's gx opens a bare address there", function()
  with_child(function(c)
    c.lua(NO_GX)
    T.eq(c.lua("return buf_gx()"), false, "the conversation maps gx")
    c.lua("at('" .. BARE .. "', 8)")
    c.keys("gx")
    T.eq(c.lua("return opened"), { BARE })
  end, REPLY2)
end)

-- Each user map of gx (as a pre-setup in the child) and what it leaves: it
-- runs on a title and on a row with no link, with the count and register as
-- typed, and the view opens nothing itself.
local USER_GX = {
  {
    "a global Lua map made before the chat opened",
    [[vim.keymap.set("n", "gx", function() hits[#hits + 1] = vim.v.count .. vim.v.register end)]],
  },
  {
    "a global string map",
    [[vim.cmd([=[nnoremap gx <Cmd>lua hits[#hits + 1] = vim.v.count .. vim.v.register<CR>]=])]],
  },
  {
    "a global expr map",
    [[vim.keymap.set("n", "gx", function() hits[#hits + 1] = vim.v.count .. vim.v.register return "<Cmd>let g:expr_done = 1<CR>" end, { expr = true })]],
  },
  {
    "a buffer-local Lua map made at BufNew",
    [[vim.api.nvim_create_autocmd("BufNew", { callback = function(ev)
      vim.keymap.set("n", "gx", function() hits[#hits + 1] = vim.v.count .. vim.v.register end, { buffer = ev.buf })
    end })]],
  },
  {
    "a buffer-local string map made at BufNew",
    [[vim.api.nvim_create_autocmd("BufNew", { callback = function(ev)
      vim.api.nvim_buf_set_keymap(ev.buf, "n", "gx", "<Cmd>lua hits[#hits + 1] = vim.v.count .. vim.v.register<CR>", {})
    end })]],
  },
}

for _, case in ipairs(USER_GX) do
  T.it("the user's gx is theirs in the conversation: " .. case[1], function()
    with_child(function(c)
      c.lua("at('answer,')")
      c.keys("2gx")
      c.lua("at('where do I start?')")
      c.keys('"c3gx')
      T.eq(c.lua("return hits"), { '2"', "3c" }, "the user's gx did not run as typed")
      T.eq(c.lua("return #opened"), 0, "the view opened a link itself")
    end, nil, "hits = {} " .. case[2])
  end)
end

T.it("the user's gx that leaves a command line or an operator waiting keeps it waiting", function()
  -- a command line: ":Browse " waits for its argument, on a title too
  with_child(
    function(c)
      c.lua("at('answer,')")
      c.keys("gx")
      T.eq(c.lua("return vim.api.nvim_get_mode().mode"), "c", "the command line was given up")
      T.eq(c.lua("return vim.fn.getcmdline()"), "Browse ")
      c.keys("a b<CR>")
      T.eq(c.lua("return vim.g.browsed"), "a b")
      T.eq(c.lua("return #opened"), 0)
    end,
    nil,
    [[
      vim.cmd("command! -nargs=* Browse let g:browsed = <q-args>")
      vim.cmd("nnoremap gx :Browse ")
    ]]
  )
  -- an operator: gx as y, waiting for its motion
  with_child(function(c)
    c.lua("at('where do I start?')")
    c.keys("gx")
    T.eq(c.lua("return vim.api.nvim_get_mode().mode"), "no", "the operator was given up")
    c.keys("iw")
    T.eq(c.lua("return vim.fn.getreg('\"')"), "where")
  end, nil, [[ vim.cmd("nnoremap gx y") ]])
end)

T.it("gx on a title opens its exact address in the plain and the bubbles look", function()
  for _, look in ipairs({ "plain", "bubbles" }) do
    with_child(function(c)
      c.lua("at('" .. "wiki" .. "', 2)")
      c.keys("gx")
      c.lua("at('esc')")
      c.keys("gx")
      T.eq(c.lua("return opened"), { URL7, "https://example.invalid/a)b" }, look)
    end, REPLY2, "chat_look = '" .. look .. "'")
  end
end)

-- appends and other registers -----------------------------------------------------

-- In the child: every register but the unnamed one, as getreginfo() has it.
local REGS = [==[
  function regs()
    local all = {}
    for _, r in ipairs(vim.split('0123456789abcdefghijklmnopqrstuvwxyz-', "")) do
      local i = vim.fn.getreginfo(r)
      all[r] = { i.regcontents or {}, i.regtype or "" }
    end
    return all
  end
]==]

T.it('"Ayy appends the row with its links once; the old text stays as it was; other registers too', function()
  with_child(function(c)
    c.lua(REGS)
    c.lua("at('first')")
    c.keys('"byy') -- this row, with its links: what the append must add
    local row = c.lua("return vim.fn.getreg('b', 1, true)")
    T.eq(#row, 1)
    T.contains(row[1], "[first](" .. URL3 .. ")")
    -- charwise old text, a linewise append: two rows, linewise
    c.lua("vim.fn.setreg('a', 'SENTINEL', 'v') vim.fn.setreg('c', 'OTHER', 'V') before = regs()")
    c.keys('"Ayy')
    T.eq(c.lua("return vim.fn.getreg('a', 1, true)"), { "SENTINEL", row[1] })
    T.eq(c.lua("return vim.fn.getregtype('a')"), "V")
    T.eq(c.lua("return vim.fn.getreg('\"', 1, true)"), { "SENTINEL", row[1] }, "the unnamed register")
    T.eq(
      c.lua([[
      local now, diff = regs(), {}
      for r, x in pairs(before) do
        if r ~= "a" and not vim.deep_equal(x, now[r]) then diff[#diff + 1] = r end
      end
      return diff
    ]]),
      {},
      "other registers changed"
    )
    -- again: one more row, not four
    c.keys('"Ayy')
    T.eq(c.lua("return vim.fn.getreg('a', 1, true)"), { "SENTINEL", row[1], row[1] })
    -- charwise onto charwise: Neovim joins them on one row
    c.lua("vim.fn.setreg('a', 'SENTINEL', 'v')")
    c.lua("at('Binary')")
    c.keys('"Ayiw')
    T.eq(c.lua("return vim.fn.getreg('a', 1, true)"), { "SENTINEL[Binary](" .. URL2 .. ")" })
    T.eq(c.lua("return vim.fn.getregtype('a')"), "v")
    -- a charwise append of text beside a link: the register as Neovim left it
    c.lua("vim.fn.setreg('a', 'SENTINEL', 'v')")
    c.lua("at('Read')")
    c.keys('"Ayiw')
    T.eq(c.lua("return vim.fn.getreg('a', 1, true)"), { "SENTINELRead" })
    -- linewise old text, a charwise append
    c.lua("vim.fn.setreg('a', 'OLD', 'V')")
    c.lua("at('Binary')")
    c.keys('"Ayiw')
    T.eq(c.lua("return vim.fn.getreg('a', 1, true)"), { "OLD", "[Binary](" .. URL2 .. ")" })
    T.eq(c.lua("return vim.fn.getregtype('a')"), "V")
  end)
end)

T.it("an address in <...>, a quoted title after it and parentheses in it: gx opens it, a yank gives it back", function()
  with_child(function(c)
    local text = c.lua("return table.concat(vim.api.nvim_buf_get_lines(h.bufs().history, 0, -1, false), '\\n')")
    local links = text:gsub("%[open%].-eight", ""):gsub("%[half%].-nine", "")
    T.ok(not links:find("](", 1, true) and not text:find("A title", 1, true), "Markdown shows:\n" .. text)
    T.contains(text, "wiki three")
    -- no link where the destination does not end: the text as it is, no address
    local flat = text:gsub("%s+", " ") -- a long row wraps
    T.contains(flat, '[open](https://example.invalid/x "no end) eight')
    T.contains(flat, "[half](https://example.invalid/u_(v) nine")
    T.eq(c.lua("return find('a]b seven') ~= nil"), true, "an escaped ] in the title")
    for _, case in ipairs({
      { "angle", URL5, "[angle](<" .. URL5 .. ">)" },
      { "quoted", URL6, "[quoted](" .. URL6 .. ' "A title")' },
      { "wiki", URL7, "[wiki](" .. URL7 .. ")" },
      { "esc", "https://example.invalid/a)b", "[esc](https://example.invalid/a\\)b)" },
      { "single", "https://example.invalid/s", "[single](https://example.invalid/s 'Single')" },
      { "paren", "https://example.invalid/p", "[paren](https://example.invalid/p (Paren))" },
      { "a]b", "https://example.invalid/label", "[a\\]b](https://example.invalid/label)" },
    }) do
      c.lua("at('" .. case[1] .. "')")
      c.keys("gx")
      T.eq(c.lua("return opened[#opened]"), case[2])
      c.keys("yy")
      T.contains(c.lua("return vim.fn.getreg('\"')"), case[3])
    end
    T.eq(#c.lua("return opened"), 7)
  end, REPLY2)
end)

-- fix-2: every title position, appends through the end of a row, character references

-- Neovim's own gx, as this view relies on it: it takes every url mark at the
-- cursor, also one that ends there or has no width. If a Neovim changes that,
-- this spec says so before the title-position spec below fails.
T.it("Neovim's gx reads url marks as the view expects (a mark ending at the cursor; one with no width)", function()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "LeftRight" })
  local ns = vim.api.nvim_create_namespace("chatview_links_spec_probe")
  vim.cmd("silent! only")
  local win = vim.api.nvim_get_current_win()
  local was = vim.api.nvim_win_get_buf(win)
  vim.api.nvim_win_set_buf(win, buf)
  local function urls(col)
    vim.api.nvim_win_set_cursor(win, { 1, col })
    return vim.ui._get_urls()
  end
  local ok, err = pcall(function()
    vim.api.nvim_buf_set_extmark(buf, ns, 0, 0, { end_col = 4, url = "L" })
    vim.api.nvim_buf_set_extmark(buf, ns, 0, 4, { end_col = 9, url = "R" })
    T.eq(urls(4), { "L", "R" }, "a mark that ends at the cursor") -- the reason for url_marks
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    vim.api.nvim_buf_set_extmark(buf, ns, 0, 3, { end_col = 3, url = "L" })
    vim.api.nvim_buf_set_extmark(buf, ns, 0, 4, { end_col = 9, url = "R" })
    T.eq(urls(3), { "L" }, "a mark with no width at the cursor")
    T.eq(urls(4), { "R" })
  end)
  vim.api.nvim_win_set_buf(win, was)
  vim.api.nvim_buf_delete(buf, { force = true })
  if not ok then
    error(err, 0)
  end
end)

local REPLY3 = table.concat({
  "[Left](https://example.invalid/l)[Right](https://example.invalid/r) one",
  "",
  "[X](https://example.invalid/x)[Y](https://example.invalid/y)[Z](https://example.invalid/z) two",
  "",
  "[Grüß](https://example.invalid/g)[中文](https://example.invalid/c)[é](https://example.invalid/e) three",
  "",
  "[A long title that wraps over the row here](https://example.invalid/w)[Next](https://example.invalid/n) four",
}, "\n")
local TITLES3 = {
  { "Left", "https://example.invalid/l" },
  { "Right", "https://example.invalid/r" },
  { "X", "https://example.invalid/x" },
  { "Y", "https://example.invalid/y" },
  { "Z", "https://example.invalid/z" },
  { "Grüß", "https://example.invalid/g" },
  { "中文", "https://example.invalid/c" },
  { "é", "https://example.invalid/e" },
  { "A long title that wraps over the row here", "https://example.invalid/w" },
  { "Next", "https://example.invalid/n" },
}

T.it(
  "gx at every character of every title opens exactly that title's address: side by side, one character, multibyte, wrapped; plain and bubbles",
  function()
    for _, look in ipairs({ "plain", "bubbles" }) do
      with_child(function(c)
        -- every title position, found in the rows as shown (a wrapped title is
        -- joined with one space), independent of the view's own records
        local points = c.lua(
          [=[
        local titles = ...
        local lines = vim.api.nvim_buf_get_lines(h.bufs().history, 0, -1, false)
        local flat, ranges = table.concat(lines, " "), {}
        local from = 1
        for _, t in ipairs(titles) do
          local a, b = flat:find(t[1], from, true)
          assert(a, "missing title " .. t[1])
          ranges[#ranges + 1] = { a, b, t[2] }
          from = b + 1
        end
        local points, offset = {}, 0
        for row, line in ipairs(lines) do
          local col = 0
          for ch in line:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
            local p = offset + col + 1
            for _, r in ipairs(ranges) do
              if p >= r[1] and p <= r[2] then
                points[#points + 1] = { row, col, r[3], ch }
              end
            end
            col = col + #ch
          end
          offset = offset + #line + 1
        end
        return points
      ]=],
          TITLES3
        )
        T.ok(#points >= 60, "few title points: " .. #points)
        local bad = {}
        for _, p in ipairs(points) do
          c.lua("local p = ... vim.api.nvim_win_set_cursor(win, { p[1], p[2] }) opened = {}", p)
          c.keys("gx")
          local got = c.lua("return opened")
          if not vim.deep_equal(got, { p[3] }) then
            bad[#bad + 1] = ("%s row %d col %d %q: %s"):format(look, p[1], p[2], p[4], vim.inspect(got))
          end
        end
        T.eq(bad, {}, "wrong addresses")
      end, REPLY3, "chat_look = '" .. look .. "'")
    end
  end
)

-- The reviewer's append matrix: old text char-, line- or block-wise; 'selection'
-- inclusive or exclusive; "Ayy, "Ayiw, v$"Ay, ve"Ay. Each against the same keys
-- in a plain buffer with the same rows: the register, its type, the cursor and
-- other registers as Neovim leaves them, apart from the link syntax; and a
-- char- or line-wise append keeps the address.
local REPLY_AB = "Read [Alpha](https://example.invalid/a) and [Beta](https://example.invalid/b) end."
for _, oldtype in ipairs({ "v", "V", "\0224" }) do
  for _, selection in ipairs({ "inclusive", "exclusive" }) do
    for _, key in ipairs({ '"Ayy', '"Ayiw', 'v$"Ay', 've"Ay' }) do
      local label = (oldtype == "v" and "char" or oldtype == "V" and "line" or "block") .. "-wise old text"
      T.it(("append %s, selection=%s, %s: as Neovim's, with the address"):format(label, selection, key), function()
        local got = {}
        for _, kind in ipairs({ "plain", "view" }) do
          with_child(function(c)
            if kind == "plain" then
              c.lua([[
                local lines = vim.api.nvim_buf_get_lines(h.bufs().history, 0, -1, false)
                vim.cmd("leftabove new")
                vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
                win = vim.api.nvim_get_current_win()
                local b = vim.api.nvim_get_current_buf()
                h = { bufs = function() return { history = b } end }
              ]])
            end
            c.lua("at('Alpha')")
            c.lua(
              [[local ty, sel = ... vim.o.selection = sel
                vim.fn.setreg("a", "OLD [raw](saved)", ty) vim.fn.setreg("z", "KEEP") vim.fn.setreg("0", "ZERO")]],
              oldtype,
              selection
            )
            c.keys(key)
            got[kind] = c.lua([[return { a = vim.fn.getreg("a"), type = vim.fn.getregtype("a"),
              zero = vim.fn.getreg("0"), z = vim.fn.getreg("z"), unnamed = vim.fn.getreg('"'),
              cursor = vim.api.nvim_win_get_cursor(win) }]])
          end, REPLY_AB)
        end
        if oldtype ~= "\0224" then
          T.contains(got.view.a, "[Alpha](https://example.invalid/a)", "the address is lost")
          T.eq(select(2, got.view.a:gsub("OLD %[raw%]%(saved%)", "")), 1, "the old text twice or changed")
        end
        for _, r in ipairs({ "a", "unnamed", "zero" }) do
          got.view[r] = got.view[r]:gsub("%[([^%]]+)%]%(https://example.invalid/[ab]%)", "%1")
        end
        T.eq(got.view, got.plain, "not as Neovim leaves it")
      end)
    end
  end
end

T.it(
  "character references in an address are decoded for gx (&amp; &#38; &#x26;); a yank keeps them as written",
  function()
    local reply = table.concat({
      "[Entity](https://example.invalid/?a=1&amp;b=2&#38;c=3&#x26;d=4) one",
      "",
      "[Literal](https://example.invalid/\\&amp;x) two",
      "",
      "[Odd](https://example.invalid/&nosuch;&#0;) three",
    }, "\n")
    with_child(function(c)
      for _, case in ipairs({
        {
          "Entity",
          "https://example.invalid/?a=1&b=2&c=3&d=4",
          "[Entity](https://example.invalid/?a=1&amp;b=2&#38;c=3&#x26;d=4)",
        },
        { "Literal", "https://example.invalid/&amp;x", "[Literal](https://example.invalid/\\&amp;x)" },
        { "Odd", "https://example.invalid/&nosuch;\239\191\189", "[Odd](https://example.invalid/&nosuch;&#0;)" },
      }) do
        c.lua("at('" .. case[1] .. "') opened = {}")
        c.keys("gx")
        T.eq(c.lua("return opened"), { case[2] }, case[1])
        c.keys("yy")
        T.contains(c.lua("return vim.fn.getreg('\"')"), case[3])
      end
    end, reply)
  end
)

T.it(
  'every HTML5 named reference is decoded for gx (&AMP; &colon; &sol; &COPY;, two code points); &foo; stays; the table loads only for a "&"',
  function()
    -- no "&" in any address: the table is not loaded
    with_child(function(c)
      c.lua("at('answer,')")
      c.keys("gx")
      T.eq(c.lua("return package.loaded['obelus.entities'] == nil"), true, "the table loaded with no & in an address")
    end)
    local reply = table.concat({
      "[Amp](https://example.invalid/?a=1&AMP;b=2) one",
      "",
      "[Colon](https&colon;&sol;&sol;example.invalid/c) two",
      "",
      "[Copy](https://example.invalid/&COPY;) three",
      "",
      "[Two](https://example.invalid/&NotEqualTilde;) four",
      "",
      "[Foo](https://example.invalid/&foo;x) five",
    }, "\n")
    with_child(function(c)
      for _, case in ipairs({
        { "Amp", "https://example.invalid/?a=1&b=2", "[Amp](https://example.invalid/?a=1&AMP;b=2)" },
        { "Colon", "https://example.invalid/c", "[Colon](https&colon;&sol;&sol;example.invalid/c)" },
        { "Copy", "https://example.invalid/\194\169", "[Copy](https://example.invalid/&COPY;)" },
        { "Two", "https://example.invalid/\226\137\130\204\184", "[Two](https://example.invalid/&NotEqualTilde;)" },
        { "Foo", "https://example.invalid/&foo;x", "[Foo](https://example.invalid/&foo;x)" },
      }) do
        c.lua("at('" .. case[1] .. "') opened = {}")
        c.keys("gx")
        T.eq(c.lua("return opened"), { case[2] }, case[1])
        c.keys("yy")
        T.contains(c.lua("return vim.fn.getreg('\"')"), case[3])
      end
      T.eq(c.lua("return package.loaded['obelus.entities'] ~= nil"), true)
    end, reply)
  end
)

-- 3. with markview and render-markdown loaded -------------------------------------

local has_mv, has_rm = pcall(require, "markview"), pcall(require, "render-markdown")

T.it_when(
  has_mv and has_rm,
  "with markview and render-markdown set up, plain and bubbles: gx opens the exact address, no gx map",
  function()
    local rtp = {} -- the plugins' folders, as the caller has them on its runtimepath
    for _, name in ipairs({ "markview", "render-markdown" }) do
      local file = vim.api.nvim_get_runtime_file("lua/" .. name .. "/init.lua", false)[1]
        or vim.api.nvim_get_runtime_file("lua/" .. name .. ".lua", false)[1]
      rtp[#rtp + 1] = vim.fn.fnamemodify(file, ":p"):match("^(.*)/lua/")
    end
    for _, look in ipairs({ "plain", "bubbles" }) do
      with_child(
        function(c)
          c.lua(NO_GX)
          T.eq(c.lua("return package.loaded.markview ~= nil and package.loaded['render-markdown'] ~= nil"), true)
          T.eq(c.lua("return buf_gx()"), false, "the conversation maps gx")
          c.lua("at('wiki', 2)")
          c.keys("gx")
          c.lua("at('angle')")
          c.keys("gx")
          T.eq(c.lua("return opened"), { URL7, URL5 }, look)
        end,
        REPLY2,
        "chat_look = '"
          .. look
          .. "' for _, p in ipairs("
          .. vim.inspect(rtp)
          .. ") do vim.opt.rtp:prepend(p) end "
          .. "require('markview').setup({}) require('render-markdown').setup({})"
      )
    end
  end
)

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
