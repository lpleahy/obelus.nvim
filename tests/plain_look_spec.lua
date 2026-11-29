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

T.it("an open api.open_chat view and its reply box pick the plain look up live", function()
  with_theme(function()
    fresh({ render = { transparent = false } })
    for _, name in ipairs(api.backends()) do
      api.unregister_backend(name)
    end
    local chats = {
      s1 = {
        id = "s1",
        turns = {
          { author = "you", text = "what is a base case?", turn_id = "u1" },
          { author = "agent", text = "The input you answer **without** recursing." },
        },
      },
    }
    api.register_backend({
      name = "talk",
      schemes = { "talk" },
      match = function(bufnr)
        return vim.api.nvim_buf_get_name(bufnr):match("^talk://") ~= nil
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
          return vim.deepcopy(chats[id])
        end,
      },
      transport = {
        send = function()
          return function() end
        end,
      },
    })
    local ok, err = pcall(function()
      vim.cmd("vsplit")
      local win = vim.api.nvim_get_current_win()
      local h = api.open_chat({ backend = "talk", id = "s1", win = win, title = "study chat" })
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
          if d.hl_group then
            seen[d.hl_group] = true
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
      local painted = 0
      local chatview = require("obelus.chatview")
      local real = chatview.refresh
      chatview.refresh = function(...)
        painted = painted + 1
        return real(...)
      end
      vim.cmd("ObelusTransparent on")
      chatview.refresh = real
      T.eq(painted, 1, "the open chat views repaint at once")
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
    for _, name in ipairs(api.backends()) do
      api.unregister_backend(name)
    end
    if not ok then
      error(err, 0)
    end
  end)
end)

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
