-- The plain look (render.transparent) toggled live: :ObelusTransparent and
-- <prefix>O, session-scoped. Invented fixtures only; no CLI, no network.
T.describe("plain_look")

local api = require("obelus.api")

-- the groups that lose their fill in the plain look ...
local FILLED = {
  "ObelusThreadBg",
  "ObelusThreadText",
  "ObelusReplyBg",
  "ObelusReplyText",
  "ObelusReplyBold",
  "ObelusReplyCode",
  "ObelusInput",
  "ObelusInputBorder",
  "ObelusInputBar",
  "ObelusInputHeader",
}
-- ... and the bar and divider, which keep their colour either way
local KEPT = { "ObelusReplyBar", "ObelusReplyRule" }

local function hl(name)
  return vim.api.nvim_get_hl(0, { name = name, link = false })
end

local function bgs()
  local out = {}
  for _, g in ipairs(FILLED) do
    out[g] = hl(g).bg
  end
  return out
end

local function fgs()
  local out = {}
  for _, g in ipairs(KEPT) do
    out[g] = hl(g).fg
  end
  return out
end

local function assert_filled(want_fill, what)
  for _, g in ipairs(FILLED) do
    if want_fill then
      T.ok(hl(g).bg ~= nil, g .. " should carry a bg " .. what)
    else
      T.is_nil(hl(g).bg, g .. " should have no bg " .. what)
    end
  end
end

-- A themed Normal bg, so the opaque branch has a real colour to blend with;
-- restored afterwards (even on failure) so it never leaks into a later spec.
local function with_theme(fn)
  -- start in a plain window. nvim_get_hl resolves through the winhighlight the
  -- current window had when it was last entered or drawn, so an earlier spec's
  -- remap can linger until a redraw: redraw once the remap is gone.
  vim.cmd("silent! only")
  vim.cmd("enew")
  vim.wo.winhighlight = ""
  vim.cmd("redraw")
  vim.api.nvim_set_hl(0, "Normal", { fg = 0xcdd6f4, bg = 0x1e1e2e })
  local ok, err = pcall(fn)
  vim.api.nvim_set_hl(0, "Normal", {})
  vim.cmd("silent! only")
  vim.cmd("enew")
  if not ok then
    error(err, 0)
  end
end

-- setup() derives the highlight groups only on the first call (did_setup latch),
-- so after T.fresh() re-derive them the way the ColorScheme autocmd would.
local function fresh(opts)
  local ctx = T.fresh(opts)
  require("obelus.thread").setup_highlights()
  return ctx
end

T.it(":ObelusTransparent on / off flips the fills both ways; bar and divider keep their colour", function()
  with_theme(function()
    local ctx = fresh({ render = { transparent = false } })
    assert_filled(true, "with the configured opaque look")
    local before_bg, before_fg = bgs(), fgs()
    for _, g in ipairs(KEPT) do
      T.ok(before_fg[g] ~= nil, g .. " has a colour")
    end
    vim.cmd("ObelusTransparent on")
    assert_filled(false, "after :ObelusTransparent on")
    T.eq(fgs(), before_fg, "bar and divider keep their colour")
    T.eq(ctx.config.transparent(), true)
    vim.cmd("ObelusTransparent off")
    assert_filled(true, "after :ObelusTransparent off")
    T.eq(bgs(), before_bg, "the same fills come back")
    T.eq(fgs(), before_fg)
    vim.cmd("ObelusTransparent") -- no argument toggles
    assert_filled(false, "after a bare :ObelusTransparent")
    vim.cmd("ObelusTransparent toggle")
    assert_filled(true, "after :ObelusTransparent toggle")
    T.eq(vim.fn.getcompletion("ObelusTransparent ", "cmdline"), { "on", "off", "toggle" })
  end)
end)

T.it("<prefix>O flips the plain look both ways; keys.overrides.O = false removes the key", function()
  with_theme(function()
    fresh({ render = { transparent = false } })
    local m = vim.fn.maparg("<leader>oO", "n", false, true)
    T.eq(m.desc, "obelus: toggle plain look (transparent)")
    local before_bg, before_fg = bgs(), fgs()
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<leader>oO", true, false, true), "mx", false)
    assert_filled(false, "after <prefix>O")
    T.eq(fgs(), before_fg, "bar and divider keep their colour")
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<leader>oO", true, false, true), "mx", false)
    assert_filled(true, "after a second <prefix>O")
    T.eq(bgs(), before_bg)
    -- configurable like every prefix key (a prefix this spec owns: keymaps only add)
    local init = require("obelus.init")
    init._keymaps({ prefix = "<leader>ZZP", disabled = {}, overrides = { O = false } })
    T.eq(vim.fn.maparg("<leader>ZZPO", "n"), "", "O = false leaves no mapping")
    T.ok(vim.fn.maparg("<leader>ZZPB", "n") ~= "", "the other look keys stay")
    init._keymaps({ prefix = "<leader>ZZp", disabled = {}, overrides = { O = "<leader>ZZq" } })
    T.eq(vim.fn.maparg("<leader>ZZq", "n", false, true).desc, "obelus: toggle plain look (transparent)")
    T.eq(vim.fn.exists(":ObelusTransparent"), 2, "the command stays")
  end)
end)

T.it("the configured value is the starting state, in both directions", function()
  with_theme(function()
    local ctx = fresh({ render = { transparent = true } })
    T.eq(ctx.config.transparent(), true)
    assert_filled(false, "with transparent = true configured")
    vim.cmd("ObelusTransparent") -- the first toggle goes from the configured value
    T.eq(ctx.config.transparent(), false)
    assert_filled(true, "after toggling off a configured transparent = true")

    ctx = fresh({ render = { transparent = false } })
    T.eq(ctx.config.transparent(), false)
    assert_filled(true, "with transparent = false configured")
    vim.cmd("ObelusTransparent")
    T.eq(ctx.config.transparent(), true)
    assert_filled(false, "after toggling on a configured transparent = false")
  end)
end)

T.it("the toggle is session-only: your config and the review files are never written", function()
  with_theme(function()
    local user = { render = { transparent = false }, persist = { backend = "data", auto = true } }
    local ctx = fresh(user)
    local file = ctx.root .. "/f.lua"
    vim.fn.writefile({ "local a = 1" }, file)
    vim.cmd("edit " .. file)
    ctx.store.add(T.comment({ file = vim.fn.fnamemodify(file, ":p"), comment = "an invented note" }))
    vim.cmd("ObelusTransparent on")
    T.eq(user.render.transparent, false, "the config table you passed is untouched")
    T.eq(ctx.config.ui.transparent, true, "the session override holds the toggle")
    T.eq(ctx.config.transparent(), true)
    ctx.store.save()
    local written = vim.fn.globpath(ctx.root, "**", true, true)
    for _, d in ipairs({ vim.fn.stdpath("data"), vim.fn.stdpath("state"), vim.fn.stdpath("config") }) do
      vim.list_extend(written, vim.fn.globpath(d, "**", true, true))
    end
    local files = 0
    for _, f in ipairs(written) do
      if vim.fn.filereadable(f) == 1 and f ~= file then
        files = files + 1
        local text = table.concat(vim.fn.readfile(f, "b"), "\n")
        T.ok(not text:find("transparent", 1, true), "the toggle was written to " .. f)
      end
    end
    T.ok(files > 0, "the review was saved somewhere to inspect")
    -- a re-run of setup() (a plugin manager reload) keeps the session toggle
    ctx.obelus.setup({ root = ctx.root, persist = { backend = "data", auto = false }, render = { transparent = false } })
    T.eq(ctx.config.transparent(), true)
    assert_filled(false, "after a re-run of setup()")
    -- and a fresh session (T.fresh resets config.ui, as a restart would) starts from the config again
    ctx = fresh({ render = { transparent = false } })
    T.eq(ctx.config.transparent(), false)
  end)
end)

-- Run fn(win, h, sends) with an open api.open_chat view of an invented chat:
-- `extra` more agent turns; sends[i] is the emit of the i-th send.
local function with_chat(extra, fn)
  with_theme(function()
    fresh({ render = { transparent = false }, keys = { band_scroll = { up = "<A-u>", down = "<A-d>" } } })
    local function clear()
      for _, name in ipairs(api.backends()) do
        api.unregister_backend(name)
      end
    end
    clear()
    local chat = {
      id = "s1",
      turns = {
        { author = "you", text = "what is a base case?", turn_id = "u1" },
        { author = "agent", text = "The input you answer **without** recursing." },
      },
    }
    for i = 1, extra do
      chat.turns[#chat.turns + 1] = { author = "agent", text = "invented row " .. i }
    end
    local sends = {}
    local function none() end
    api.register_backend({
      name = "talk",
      schemes = { "talk" },
      turn_events = true,
      match = function(bufnr)
        return vim.api.nvim_buf_get_name(bufnr):match("^talk://") ~= nil
      end,
      store = {
        list = function()
          return {}
        end,
        create = none,
        update = none,
        delete = none,
        resolve = none,
        get_chat = function(id)
          return id == "s1" and vim.deepcopy(chat) or nil
        end,
      },
      transport = {
        send = function(_, emit)
          sends[#sends + 1] = emit
          return none
        end,
      },
    })
    local ok, err = pcall(function()
      vim.cmd("vsplit")
      local win = vim.api.nvim_get_current_win()
      fn(win, api.open_chat({ backend = "talk", id = "s1", win = win, title = "study chat" }), sends)
    end)
    vim.cmd("stopinsert")
    clear()
    if not ok then
      error(err, 0)
    end
  end)
end

T.it("an open api.open_chat view and its reply box pick the plain look up live", function()
  with_chat(0, function(win, h)
    T.ok(h and h.valid(), "no handle")
    local hist, input = h.bufs().history, h.bufs().input
    local box = vim.fn.bufwinid(input)
    T.ok(box ~= -1, "the reply box is open")
    vim.api.nvim_buf_set_lines(input, 0, -1, false, { "a draft in the box" })
    T.contains(vim.wo[box].winhighlight, "Normal:ObelusInput")
    local function groups()
      local seen = {}
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(hist, -1, 0, -1, { details = true })) do
        local d = m[4]
        for _, g in ipairs({ d.hl_group or false, d.line_hl_group or false }) do
          if g then
            seen[g] = true
          end
        end
        for _, vl in ipairs(d.virt_lines or {}) do
          for _, chunk in ipairs(vl) do
            if type(chunk[2]) == "string" then
              seen[chunk[2]] = true
            end
          end
        end
        for _, chunk in ipairs(d.virt_text or {}) do
          if type(chunk[2]) == "string" then
            seen[chunk[2]] = true
          end
        end
      end
      return seen
    end
    local used = groups()
    T.ok(used.ObelusReplyText or used.ObelusThreadText, "the history paints with the bubble groups")
    local tick = vim.api.nvim_buf_get_changedtick(hist)
    vim.cmd("ObelusTransparent on")
    T.eq(vim.api.nvim_buf_get_changedtick(hist), tick, "the groups alone change: the history is not rewritten")
    T.ok(h.valid(), "the view stays open")
    T.eq(h.win(), win, "nothing is reopened")
    T.eq(vim.fn.bufwinid(input), box, "the same reply box")
    T.eq(vim.api.nvim_buf_get_lines(input, 0, -1, false), { "a draft in the box" }, "the draft is kept")
    for g in pairs(groups()) do
      if g:match("^Obelus") then
        T.is_nil(hl(g).bg, g .. " in the open view still has a bg")
      end
    end
    T.is_nil(hl("ObelusInput").bg, "the reply box went see-through")
    T.ok(hl("ObelusReplyBar").fg ~= nil, "the reply bar keeps its colour")
    vim.cmd("ObelusTransparent off")
    T.ok(hl("ObelusInput").bg ~= nil, "the reply box fill comes back")
    T.ok(hl("ObelusReplyText").bg ~= nil, "the bubble fill comes back")
    -- toggled from INSIDE the reply box (its Normal is remapped to ObelusInput):
    -- the colours still come from the theme, not from the box's own group
    local clean = bgs()
    vim.api.nvim_set_current_win(box)
    vim.cmd("redraw") -- nvim_get_hl resolves through a window's winhighlight once it is drawn
    vim.cmd("ObelusTransparent on")
    assert_filled(false, "after :ObelusTransparent on from the reply box")
    vim.cmd("ObelusTransparent off")
    T.eq(bgs(), clean, "the same fills come back when toggled from the reply box")
    vim.cmd("ObelusTransparent off")
    T.eq(bgs(), clean, "and stay put on a repeat")
    h.close()
  end)
end)

-- every Obelus group, the markview and render-markdown twins included
local function table_of_groups()
  local out = {}
  for name, def in pairs(vim.api.nvim_get_hl(0, {})) do
    if name:match("^Obelus") then
      out[name] = def
    end
  end
  return out
end

for _, case in ipairs({
  { "has winhighlight=LineNr:NonText", "LineNr:NonText" },
  { "remaps Normal", "Normal:PlainLookSpecTheme" },
}) do
  local what, remap = case[1], case[2]
  T.it("from the reply box, the theme's colours are read when every normal window " .. what, function()
    with_chat(0, function(win, h)
      local outside = vim.fn.win_getid(vim.fn.winnr("#"))
      local box = vim.fn.bufwinid(h.bufs().input)
      -- what both looks are, derived from a window with no remap
      vim.api.nvim_set_current_win(outside)
      vim.cmd("redraw")
      vim.cmd("ObelusTransparent on")
      local plain = table_of_groups()
      vim.cmd("ObelusTransparent off")
      local opaque = table_of_groups()
      T.ok(opaque.Obelus_RenderMdBullet and opaque.Obelus_MarkviewHeading1, "the renderers' twins are compared too")

      vim.api.nvim_set_hl(0, "PlainLookSpecTheme", { fg = 0xd0c0b0, bg = 0x453219 })
      vim.wo[outside].winhighlight, vim.wo[win].winhighlight = remap, remap
      vim.api.nvim_set_current_win(box)
      vim.cmd("redraw!") -- nvim_get_hl resolves through a window's winhighlight once it is drawn
      T.eq(hl("Normal").bg, hl("ObelusInput").bg, "the box's remap is in force")
      local function windows()
        return {
          list = vim.api.nvim_list_wins(),
          bufs = vim.api.nvim_list_bufs(),
          current = vim.api.nvim_get_current_win(),
          previous = vim.fn.win_getid(vim.fn.winnr("#")),
        }
      end
      local before, seen = windows(), {}
      local ns = vim.api.nvim_create_namespace("plain_look_spec_on_key")
      vim.on_key(function(k)
        seen[#seen + 1] = vim.fn.keytrans(k)
      end, ns)
      local g = vim.api.nvim_create_augroup("plain_look_spec_probe", { clear = true })
      vim.api.nvim_create_autocmd({ "WinEnter", "WinLeave", "WinNew", "WinClosed", "BufEnter", "BufLeave" }, {
        group = g,
        callback = function(a)
          seen[#seen + 1] = a.event
        end,
      })
      local got = {}
      local ok, err = pcall(function()
        for _, look in ipairs({ "on", "off" }) do
          vim.cmd("ObelusTransparent " .. look)
          got[look] = { groups = table_of_groups(), windows = windows() }
          vim.cmd("redraw!")
        end
      end)
      vim.on_key(nil, ns)
      vim.api.nvim_del_augroup_by_id(g)
      if not ok then
        error(err, 0)
      end
      T.eq(got.on.groups, plain, "on: the colours of the theme")
      T.eq(got.off.groups, opaque, "off: the same colours come back")
      T.eq(got.on.windows, before)
      T.eq(got.off.windows, before)
      T.eq(seen, {}, "keys or window events during the toggles")
      h.close()
    end)
  end)
end

T.it(":colorscheme from the reply box in the plain look derives what a normal window does", function()
  local scheme = vim.g.colors_name
  local ok, err = pcall(with_chat, 0, function(_, h)
    local outside = vim.fn.win_getid(vim.fn.winnr("#"))
    local box = vim.fn.bufwinid(h.bufs().input)
    vim.cmd("ObelusTransparent on")
    vim.api.nvim_set_current_win(outside)
    vim.cmd("redraw!")
    vim.cmd("colorscheme desert")
    local clean = table_of_groups()
    vim.cmd("colorscheme default")
    vim.api.nvim_set_current_win(box)
    vim.cmd("redraw!")
    vim.cmd("colorscheme desert")
    T.eq(table_of_groups(), clean)
    h.close()
  end)
  vim.cmd("colorscheme " .. (scheme or "default"))
  vim.g.colors_name = scheme
  if not ok then
    error(err, 0)
  end
end)

T.it("colours follow links and @group parents as Neovim does in a window with no remap", function()
  with_theme(function()
    vim.api.nvim_set_hl(0, "@plainspec", { fg = 0x112233 })
    vim.api.nvim_set_hl(0, "@plainspec.empty", {})
    vim.api.nvim_set_hl(0, "PlainLookSpecLink", { link = "@plainspec.unset.lang" })
    for _, name in ipairs({ "@plainspec.unset", "@plainspec.unset.lang", "@plainspec.empty", "PlainLookSpecLink" }) do
      fresh({ render = { colors = { accent = name } } })
      local want = hl(name).fg
      if name == "@plainspec.empty" then
        T.is_nil(want, "a group set to {} does not take its parent's colour")
        want = hl("Keyword").fg or hl("Statement").fg or hl("Special").fg or 0xbb9af7 -- the accent's fallbacks
      else
        T.eq(want, 0x112233)
      end
      T.eq(hl("ObelusBorder").fg, want, name)
    end
  end)
end)

-- theme_hl() itself, without color()'s pcall around it
local PREAMBLE = [[
  local function upvalue(fn, want)
    for i = 1, 100 do
      local name, value = debug.getupvalue(fn, i)
      if name == want or not name then
        return assert(value, want)
      end
    end
  end
  local color = upvalue(upvalue(require("obelus.thread").palette, "resolve_palette"), "color")
  local reader = upvalue(color, "theme_hl")
]]
local reader = assert(loadstring(PREAMBLE .. "return reader"))()

local function native(name)
  return vim.api.nvim_get_hl(0, { name = name, link = false })
end

-- Run Lua in a child Neovim (highlight groups can never be deleted, and only a new
-- process has a first setup()); returns what the script's result(value) was given.
local function in_child(body)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local script, out = dir .. "/child.lua", dir .. "/out.json"
  local repo = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
  local head = ("dofile(%q)('plain_look_spec child')\n"):format(repo .. "/tests/xdg_guard.lua")
  head = head .. ("local dir, out = %q, %q\nvim.opt.rtp:prepend(%q)\n"):format(dir, out, repo)
  head = head .. "local function result(v) vim.fn.writefile({ vim.json.encode(v) }, out) end\n"
  vim.fn.writefile(vim.split(head .. PREAMBLE .. body, "\n"), script)
  local res = vim
    .system({ vim.v.progpath, "--headless", "-n", "-u", "NONE", "-i", "NONE", "--noplugin", "-l", script }, { cwd = dir })
    :wait(30000)
  T.eq(res.code, 0, (res.stderr or "") .. (res.stdout or ""))
  return vim.json.decode(table.concat(vim.fn.readfile(out), "\n"))
end

T.it("setup and both toggles read each group on a deep accent's path once, and never the full table", function()
  local rows = in_child([==[
    local api, get, cmd = vim.api, vim.api.nvim_get_hl, vim.api.nvim_cmd
    local n
    local function count(kind)
      n[kind] = n[kind] + 1
      if n.single + n.full > 5000 then
        error("too many reads") -- doubling work must fail here, not hang
      end
    end
    api.nvim_get_hl = function(ns, o)
      count((o.name or o.id) and "single" or "full")
      return get(ns, o)
    end
    api.nvim_cmd = function(c, o)
      if c.cmd == "highlight" then
        count("query")
      end
      return cmd(c, o)
    end
    api.nvim_set_hl(0, "Keyword", { fg = 0xabcdef })
    api.nvim_set_hl(0, "@deep", { fg = 0x123456 })
    -- 200 levels do not fit in a name of nvim's 200 bytes: 100 links take turns with 100 parents
    for i = 1, 100 do
      api.nvim_set_hl(0, "@mix" .. i, { link = i == 100 and "@deep" or "@mix" .. (i + 1) .. ".u" })
    end
    local rows = {}
    for _, case in ipairs({
      { 0, "@deep" },
      { 1, "@deep" .. (".unset"):rep(1) },
      { 5, "@deep" .. (".unset"):rep(5) },
      { 15, "@deep" .. (".unset"):rep(15) },
      { 50, "@deep" .. (".u"):rep(50) },
      { 200, "@mix1.u" },
      { 200, "@deep" .. (".unset"):rep(200) }, -- 1205 bytes: nvim refuses the name
    }) do
      local depth, accent = case[1], case[2]
      package.loaded["obelus"] = nil -- a first setup() each time
      require("obelus.config").ui = {}
      local row = { depth = depth, bytes = #accent, runs = {} }
      for _, run in ipairs({ "setup", "on", "off" }) do
        n = { single = 0, full = 0, query = 0 }
        local ok, err = true, nil
        if run == "setup" then
          ok, err = pcall(require("obelus").setup, {
            root = dir,
            persist = { backend = "data", auto = false },
            render = { transparent = false, colors = { accent = accent } },
            keys = false,
          })
        else
          ok, err = pcall(vim.cmd, "ObelusTransparent " .. run)
        end
        local got = n
        got.error = not ok and tostring(err) or nil
        n = { single = 0, full = 0, query = 0 }
        got.run, got.fg = run, get(0, { name = "ObelusBorder", link = false }).fg
        row.runs[#row.runs + 1] = got
      end
      -- what nvim says, read last: its own read creates the groups it names
      local ok, want = pcall(get, 0, { name = accent, link = false })
      row.want = ok and want.fg or 0xabcdef
      rows[#rows + 1] = row
    end
    result(rows)
  ]==])
  T.eq(#rows, 7)
  for _, row in ipairs(rows) do
    for i, r in ipairs(row.runs) do
      local what = ("%s, depth %d, %d bytes"):format(r.run, row.depth, row.bytes)
      T.eq(r.fg, row.want, what)
      T.eq(r.full, 0, "full-table reads: " .. what)
      -- a derivation resolves the accent twice (the palette, markview's twins), one
      -- read and one query at most per level; past nvim's 100 steps the walk ends,
      -- and an accent with no colour costs one more read, of Keyword, each time
      local least = rows[1].runs[i]
      local levels = row.bytes > 200 and 0 or math.min(row.depth, 100)
      local fallback = row.want == 0xabcdef and 2 or 0
      T.ok(r.single <= least.single + 2 * levels + fallback, ("%d reads: %s"):format(r.single, what))
      T.ok(r.query <= least.query + 2 * levels, ("%d queries: %s"):format(r.query, what))
      if levels > 0 and levels < 100 then
        T.eq(r.single, least.single + 2 * levels, "the reads grow in line with the depth: " .. what)
      end
      T.is_nil(r.error, what)
    end
  end
  T.eq(rows[4].want, 0x123456, "fifteen levels have their colour")
  T.eq(rows[5].want, 0x123456, "fifty levels too")
end)

T.it("a chain of 99, 100, 101 or 105 links gives the colour Neovim gives", function()
  with_theme(function()
    vim.api.nvim_set_hl(0, "PlainLookLeaf", { fg = 0x123456 })
    for i = 1, 105 do
      vim.api.nvim_set_hl(
        0,
        "PlainLookChain" .. i,
        { link = i == 1 and "PlainLookLeaf" or "PlainLookChain" .. (i - 1) }
      )
    end
    for _, links in ipairs({ 99, 100, 101, 105 }) do
      local name = "PlainLookChain" .. links
      T.eq(reader(name), native(name), name)
      T.eq(native(name).fg, links <= 100 and 0x123456 or nil, "nvim follows 100 links: " .. name)
      fresh({ render = { colors = { accent = name } } })
      local fallback = hl("Keyword").fg or hl("Statement").fg or hl("Special").fg or 0xbb9af7
      T.eq(hl("ObelusBorder").fg, native(name).fg or fallback, name)
    end
  end)
end)

T.it("link, self and parent/link loops end inside the reader, where Neovim's 100 steps end", function()
  local set = vim.api.nvim_set_hl
  set(0, "PlainLookSelf", { link = "PlainLookSelf" })
  set(0, "@plainloop", { link = "@plainloop.child" })
  set(0, "@plainlong", { link = "@plainlong.a.b.c" })
  -- a link made over a colour keeps the colour, so where a loop ends shows
  for i = 1, 3 do
    vim.cmd(("highlight PlainLookLoop%d guifg=#00000%d"):format(i, i))
  end
  for i = 1, 3 do
    vim.cmd(("highlight! link PlainLookLoop%d PlainLookLoop%d"):format(i, i % 3 + 1))
  end
  set(0, "PlainLookIntoLoop", { link = "plainlookLOOP2" }) -- group names ignore case
  T.ok(native("PlainLookLoop1").fg, "nvim gives a loop's leftover colour")
  for _, name in ipairs({
    "PlainLookSelf",
    "@plainloop",
    "@plainloop.child",
    "@plainloop.child.deeper",
    "@plainlong",
    "@plainlong.a.b",
    "PlainLookLoop1",
    "PlainLookLoop2",
    "PLAINLOOKloop3",
    "PlainLookIntoLoop",
  }) do
    local get, reads = vim.api.nvim_get_hl, {}
    vim.api.nvim_get_hl = function(ns, o)
      local key = o.name and o.name:upper() or "the full table"
      reads[key] = (reads[key] or 0) + 1
      return get(ns, o)
    end
    local ok, got = pcall(reader, name)
    vim.api.nvim_get_hl = get
    T.ok(ok, name .. ": " .. tostring(got))
    T.eq(got, native(name), name)
    for group, times in pairs(reads) do
      T.eq(times, 1, name .. " reads " .. group)
    end
  end
end)

T.it("an unset or cleared @a.b takes @a's colour, one set to {} does not; no read makes a group", function()
  local set = vim.api.nvim_set_hl
  set(0, "@plainkind", { fg = 0x112233, bold = true })
  set(0, "@plainkind.set", {})
  set(0, "@plainkind.cleared", { fg = 0x445566 })
  vim.cmd("highlight clear @plainkind.cleared")
  vim.cmd("highlight @plainkind.was guifg=#445566") -- in the full table as {}, like .set
  vim.cmd("highlight clear @plainkind.was")
  set(0, "@plainkind.cterm", { ctermfg = 3 })
  local names = {}
  for _, kind in ipairs({ "set", "cleared", "was", "cterm", "unset" }) do
    vim.list_extend(names, { "@plainkind." .. kind, "@plainkind." .. kind .. ".lua", "@PlainKind." .. kind .. ".Lua" })
  end
  vim.list_extend(names, { "PlainLookNoSuchGroup", "@", "@.plain", "@plainkind." })
  names[#names + 1] = "@plainkind." .. ("a"):rep(189) -- 200 bytes, the longest name nvim takes
  local before, got = vim.api.nvim_get_hl(0, {}), {}
  -- the full table leaves out a group that was made but never set; ids are given
  -- out in order, so two new ones are neighbours only if nothing was made between
  local id = vim.api.nvim_get_hl_id_by_name("PlainLookIdBefore")
  for i, name in ipairs(names) do
    got[i] = reader(name)
  end
  T.eq(vim.api.nvim_get_hl_id_by_name("PlainLookIdAfter"), id + 1, "reading made a group")
  T.eq(vim.api.nvim_get_hl(0, {}), before, "reading changed a group")
  for i, name in ipairs(names) do
    T.eq(got[i], native(name), name)
  end
  T.eq(reader("@plainkind.was.lua").fg, 0x112233)
  T.is_nil(next(reader("@plainkind.set.lua")))
  -- nvim refuses these names (E1249, E5248), so their parent gives them nothing
  T.is_nil(next(reader("@plainkind." .. ("b"):rep(190))), "201 bytes")
  T.is_nil(next(reader("@plainkind.b c")), "a space")
end)

T.it("each derivation reads the theme again: a group changed in between shows its new colour", function()
  with_theme(function()
    vim.api.nvim_set_hl(0, "@plainchange", { fg = 0x111111 })
    vim.api.nvim_set_hl(0, "PlainLookChange", { link = "@plainchange.unset" })
    fresh({ render = { transparent = false, colors = { accent = "PlainLookChange" } } })
    T.eq(hl("ObelusBorder").fg, 0x111111)
    vim.api.nvim_set_hl(0, "@plainchange", { fg = 0x222222 })
    T.eq(require("obelus.thread").palette().brand, 0x222222, "palette()")
    vim.cmd("ObelusTransparent on")
    T.eq(hl("ObelusBorder").fg, 0x222222, "the toggle")
    vim.api.nvim_set_hl(0, "@plainchange.unset", { fg = 0x333333 })
    vim.api.nvim_exec_autocmds("ColorScheme", { group = "obelus" })
    T.eq(hl("ObelusBorder").fg, 0x333333, "ColorScheme")
    T.eq(hl("Obelus_MarkviewPalette7").fg, 0x333333, "the markview twins")
  end)
end)

T.it("random links, parents, cleared and unset groups and loops read as Neovim reads them", function()
  local out = in_child([==[
    local api, seed0, graphs = vim.api, 1, 60
    local state
    local function rnd(n)
      state = (state * 1103515245 + 12345) % 2147483648
      return math.floor(state / 65536) % n + 1
    end
    local differ, reads = {}, 0
    for seed = seed0, seed0 + graphs - 1 do
      state = seed * 7919
      local p = "G" .. seed .. "_" -- fresh names for every graph
      local names = { p .. 1, p .. 2, p .. 3 }
      for _, root in ipairs({ "@" .. p .. "a", "@" .. p .. "b" }) do
        for depth = 0, 3 do
          names[#names + 1] = root .. (".x"):rep(depth)
        end
      end
      for _, name in ipairs(names) do
        local kind, to, fg = rnd(8), names[rnd(#names)], rnd(0xffffff)
        local hi = ("highlight %s guifg=#%06x guisp=#00ff00 gui=bold"):format(name, fg)
        if kind <= 2 then
          api.nvim_set_hl(0, name, { link = to })
        elseif kind == 3 then
          api.nvim_set_hl(0, name, { fg = fg, bg = rnd(0xffffff), bold = true })
        elseif kind == 4 then
          api.nvim_set_hl(0, name, {})
        elseif kind == 5 then
          vim.cmd(hi)
          vim.cmd("highlight clear " .. name)
        elseif kind == 6 then
          vim.cmd(hi)
          vim.cmd("highlight! link " .. name .. " " .. to)
        end -- 7 and 8 stay unset
      end
      for _, name in ipairs(names) do
        local got = reader(name) -- first: nvim's own read creates the group
        local want = api.nvim_get_hl(0, { name = name, link = false })
        reads = reads + 1
        for _, attr in ipairs({ "fg", "bg", "sp", "bold" }) do
          if got[attr] ~= want[attr] then
            differ[#differ + 1] = ("seed %d %s %s: %s, nvim %s"):format(seed, name, attr, got[attr], want[attr])
          end
        end
      end
    end
    result({ differ = differ, reads = reads })
  ]==])
  T.eq(out.reads, 660)
  T.eq(out.differ, {})
end)

for _, up in ipairs({ false, true }) do
  local state = up and "scrolled up" or "following the bottom"
  T.it("a toggle keeps the history cursor and view while a reply streams, " .. state, function()
    with_chat(40, function(win, h, sends)
      local hist, input = h.bufs().history, h.bufs().input
      local box = vim.fn.bufwinid(input)
      h.set_draft("and for fibonacci?")
      T.eq(h.send(), true)
      local emit = sends[1]
      emit({ type = "start" })
      emit({ type = "delta", text = "Two base cases. " })
      require("obelus.chatview").refresh() -- the progress tick
      vim.api.nvim_buf_set_lines(input, 0, -1, false, { "a draft", "on two lines" })
      vim.api.nvim_win_set_cursor(box, { 2, 3 })
      vim.cmd("redraw")
      if up then
        vim.api.nvim_set_current_win(box)
        vim.fn.maparg("<A-u>", "n", false, true).callback()
        vim.cmd("redraw")
      end
      local function info()
        return vim.fn.getwininfo(win)[1]
      end
      local function at_bottom()
        return info().botline >= vim.api.nvim_buf_line_count(hist)
      end
      T.eq(at_bottom(), not up, "the starting state")
      -- a reading position inside the view, away from the last content line
      vim.api.nvim_set_current_win(win)
      vim.api.nvim_win_set_cursor(win, { info().topline + 2, 1 })
      vim.cmd("redraw")
      local function state_now()
        return {
          view = vim.api.nvim_win_call(win, vim.fn.winsaveview),
          cursor = vim.api.nvim_win_get_cursor(win),
          box_cursor = vim.api.nvim_win_get_cursor(box),
          box_cfg = vim.api.nvim_win_get_config(box),
          draft = vim.api.nvim_buf_get_lines(input, 0, -1, false),
          mode = vim.api.nvim_get_mode().mode,
          current = vim.api.nvim_get_current_win(),
        }
      end
      for _, from in ipairs({ win, box }) do
        vim.api.nvim_set_current_win(from)
        vim.cmd("stopinsert")
        vim.cmd("redraw")
        local before = state_now()
        for _, look in ipairs({ "on", "off" }) do
          vim.cmd("ObelusTransparent " .. look)
          vim.cmd("redraw")
          T.eq(state_now(), before, "after " .. look .. (from == box and " from the box" or " from the history"))
        end
      end
      -- a real update still follows the bottom, or holds the view
      local top = info().topline
      emit({ type = "delta", text = ("streamed words "):rep(60) })
      require("obelus.chatview").refresh()
      vim.cmd("redraw")
      if up then
        T.eq(info().topline, top, "scrolled up, a delta moved the view")
        vim.api.nvim_set_current_win(box)
        vim.fn.maparg("<M-b>", "n", false, true).callback() -- pin
        emit({ type = "delta", text = ("more words "):rep(60) })
        require("obelus.chatview").refresh()
        vim.cmd("redraw")
      end
      T.ok(info().topline > top, "the history moved on with the reply")
      T.ok(at_bottom(), "a real update follows the bottom")
      emit({ type = "done" })
      h.close()
    end)
  end)
end

T.it("the hover preview, review chat (sidebar, popup) and margin pane are re-tinted live", function()
  with_theme(function()
    local ctx = fresh({ render = { transparent = false, renderer = "builtin" } })
    local panel = require("obelus.panel")
    panel._timing.fill_throttle = 0
    local file = ctx.root .. "/f.lua"
    vim.fn.writefile({ "local a = 1", "local b = 2", "return a + b" }, file)
    vim.cmd("edit " .. file)
    local c = ctx.store.add(T.comment({ file = vim.fn.fnamemodify(file, ":p"), range = { sl = 1, el = 1 } }))
    ctx.store.add_turn(c.id, "agent", "an invented answer")
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    local function chat_win()
      local g = panel.geom()
      return g and g.win
    end
    -- the hover preview
    panel.preview(c.id)
    local pw = panel.geom() == nil and panel.preview_geom().win
    T.ok(pw, "the hover preview is open")
    T.ok(not vim.wo[pw].winhighlight:find("ObelusThreadText", 1, true), "opaque preview base at open")
    vim.cmd("ObelusTransparent on")
    T.eq(panel.preview_geom().win, pw, "the same preview window")
    T.contains(vim.wo[pw].winhighlight, "NormalFloat:ObelusThreadText")
    vim.cmd("ObelusTransparent off")
    T.ok(not vim.wo[pw].winhighlight:find("ObelusThreadText", 1, true), "opaque preview base again")
    panel.hide_preview()
    -- the sidebar (a split)
    panel.open_thread(c.id, false)
    local w = chat_win()
    T.ok(w and w ~= -1, "the sidebar chat is open")
    T.ok(not vim.wo[w].winhighlight:find("Normal:ObelusThreadText", 1, true), "opaque base at open")
    vim.cmd("ObelusTransparent on")
    T.eq(chat_win(), w, "the same window")
    T.contains(vim.wo[w].winhighlight, "Normal:ObelusThreadText")
    vim.cmd("ObelusTransparent off")
    T.ok(not vim.wo[w].winhighlight:find("Normal:ObelusThreadText", 1, true), "opaque base again")
    panel.close()
    -- the popup (a float)
    vim.cmd("edit " .. file)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    panel.open_thread(c.id, true)
    w = chat_win()
    T.ok(w and w ~= -1, "the popup chat is open")
    T.contains(vim.wo[w].winhighlight, "FloatBorder:ObelusBorder")
    vim.cmd("ObelusTransparent on")
    T.contains(vim.wo[w].winhighlight, "NormalFloat:ObelusThreadText")
    T.contains(vim.wo[w].winhighlight, "FloatBorder:ObelusBorder")
    vim.cmd("ObelusTransparent off")
    T.ok(not vim.wo[w].winhighlight:find("ObelusThreadText", 1, true), "opaque popup base again")
    panel.close()
    -- the margin pane
    vim.cmd("silent! only")
    local cols = vim.o.columns
    vim.o.columns = 160
    local ok, err = pcall(function()
      vim.cmd("edit " .. file)
      local margin = require("obelus.margin")
      margin.open()
      local st = margin._state(vim.api.nvim_get_current_win()) or margin._state(vim.fn.win_getid(vim.fn.winnr("#")))
      T.ok(st and st.win, "the margin is open")
      T.ok(not vim.wo[st.win].winhighlight:find("Normal:ObelusThreadText", 1, true))
      vim.cmd("ObelusTransparent on")
      T.contains(vim.wo[st.win].winhighlight, "Normal:ObelusThreadText")
      vim.cmd("ObelusTransparent off")
      T.ok(not vim.wo[st.win].winhighlight:find("Normal:ObelusThreadText", 1, true))
      margin.toggle(false)
    end)
    vim.o.columns = cols
    if not ok then
      error(err, 0)
    end
  end)
end)
