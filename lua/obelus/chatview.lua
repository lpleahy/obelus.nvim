-- obelus.chatview: the chat view another plugin opens in a window it owns
-- (api.open_chat; see :h obelus-api-chat).
--
-- Any number of views at once, each with its own state, beside obelus's own
-- review chat (panel.lua), whose code path this module never enters. A view
-- shows one backend chat record (api.lua's standalone mirror) in the caller's
-- window: a history buffer rendered by the in-house formatter (thread.build)
-- and a reply box docked to the window's bottom. The record holds the draft,
-- a reply in flight and the display-only rows, so a closed view loses nothing.
--
-- Nothing is installed at setup(): the augroups are made on the first open.
local M = {}

-- PROVISIONAL: the interface overhaul decides the look. Every visual choice of
-- a chat view is in LOOK or WINOPTS, nowhere else.
M.LOOK = {
  formatter = "builtin", -- the in-house formatter only: markview/render-markdown are never attached
  agent_name = nil, -- the agent turn header when opts.agent_name is unset (nil = thread.build's "agent ↩")
  title = function(t) -- opts.title as a split's winbar / a bordered float's title
    return " " .. t .. " "
  end,
  title_hl = "ObelusInputHeader", -- a float title's highlight
  header_hl = "ObelusChrome", -- opts.header lines and the closed reason
  box_title = " reply ",
  -- a view's reply box (opts.box_rows sets each field for one view): `min` rows
  -- when empty, growing as you type to `max`, never leaving the history fewer
  -- than `history` rows; then the box scrolls inside itself
  box_rows = { min = 3, max = 10, history = 0 },
  look = "bubbles", -- a view's look when opts.look is unset: "bubbles" (fills) or "plain" (none)
  box_winhl = "Normal:ObelusInput,NormalFloat:ObelusInput,FloatBorder:ObelusInputBorder,"
    .. "FloatTitle:ObelusInputHeader,EndOfBuffer:ObelusInput",
}

-- The history window's options. Required by the acceptance cases: wrap,
-- linebreak, breakindent, smoothscroll off and the lastline fill (no "<<<" or
-- "@@@"). The rest is PROVISIONAL. 'fillchars' is window-local, so the user's
-- other windows keep theirs. The statuscolumn (the panel's left bar) is set
-- per view; the reply box has none, so no prompt sign.
M.WINOPTS = {
  wrap = true,
  linebreak = true,
  breakindent = true,
  smoothscroll = false,
  fillchars = "eob: ,lastline: ",
  conceallevel = 0,
  number = false,
  relativenumber = false,
  signcolumn = "no",
  foldcolumn = "0",
  cursorline = false,
  list = false,
  spell = false,
}

local views = {} ---@type table[] open views, oldest first
local seq = 0
local group -- the global augroup, made on the first open

local function store()
  return require("obelus.store")
end

local function win_ok(w)
  return w ~= nil and w ~= 0 and vim.api.nvim_win_is_valid(w) -- (0 is the current window, or win_getid's "none")
end

local function buf_ok(b)
  return b ~= nil and vim.api.nvim_buf_is_valid(b)
end

local function live(v)
  return not v.ended and win_ok(v.win) and buf_ok(v.buf) and vim.api.nvim_win_get_buf(v.win) == v.buf
end

local function is_float(w)
  return vim.api.nvim_win_get_config(w).relative ~= ""
end

local function box_text(v)
  if not buf_ok(v.ibuf) then
    return ""
  end
  return vim.trim(table.concat(vim.api.nvim_buf_get_lines(v.ibuf, 0, -1, false), "\n"))
end

-- a window's text rows (no winbar)
local function text_rows(win)
  return (vim.fn.getwininfo(win)[1] or {}).height or vim.api.nvim_win_get_height(win)
end

-- the box's rows: its text's screen height (wrapped lines count), from `min`
-- to `max`, and never so many that the history has fewer than `history` rows
-- (the box and its two border rows cover the rest of the window)
local function input_rows(v)
  local r = vim.tbl_extend("force", M.LOOK.box_rows, v.opts.box_rows or {})
  local n = r.min
  if win_ok(v.iwin) then
    n = vim.api.nvim_win_text_height(v.iwin, {}).all
  elseif buf_ok(v.ibuf) then
    n = vim.api.nvim_buf_line_count(v.ibuf)
  end
  local most = r.max
  if r.history > 0 and live(v) then
    most = math.min(most, text_rows(v.win) - 2 - r.history)
  end
  return math.max(r.min, math.min(n, most))
end

-- screen rows the bordered box covers = the blank rows reserved under the history
local function box_rows(v)
  return input_rows(v) + 2
end

-- The record's last turn when it is a "you" turn the backend stored (committed,
-- with a turn_id) and has not answered: sending it again only asks for the answer.
local function stored_unanswered(c)
  local tail = c and c.turns and c.turns[#c.turns]
  if tail and tail.author == "you" and tail.committed and tail.turn_id then
    return tail
  end
end

-- The record's draft (its trailing uncommitted "you" turn) = `text`; "" drops
-- it. With `keep` (the view closing) an empty box drops only an UNSENT draft:
-- a SENT one that got no answer (it has a turn_id and its text is unchanged
-- since it was sent, so the backend may know it) is kept, to be offered again.
-- The text of a stored unanswered turn is not a draft: nothing is saved for it.
local function save_draft(v, text, keep)
  local c = store().get(v.id)
  if not c then
    return
  end
  local tail = c.turns and c.turns[#c.turns]
  local stored = stored_unanswered(c)
  local sent = tail and tail.author == "you" and not tail.committed and tail.turn_id ~= nil
  sent = sent and tail._api_sent_text == tail.text
  if (text == "" and keep and sent) or (stored and text == stored.text) then
    return
  end
  if text ~= "" then
    store().set_pending_you(v.id, text)
  elseif tail and tail.author == "you" and not tail.committed then
    -- (also mid-reply: stream_start puts the agent turn after the turn in flight
    -- before it sets `dispatching`, so a trailing "you" draft then is a new one)
    table.remove(c.turns)
    if #c.turns == 0 then
      c.comment = "" -- set_pending_you wrote the only turn here; store.turns must not revive it
    end
  end
end

local function lines_of(list)
  local out = {}
  for _, l in ipairs(type(list) == "table" and list or {}) do
    for _, s in ipairs(vim.split(tostring(l), "\n", { plain = true })) do
      out[#out + 1] = s
    end
  end
  return out
end

-- A user's map of `lhs` in `buf`: a buffer or global one with that key, or
-- one that starts with it (our nowait map would hide it), whatever its right
-- side. `ours` (our map's callback) is not one.
local function user_map(buf, lhs, ours)
  local k = vim.keycode(lhs)
  for _, maps in ipairs({ vim.api.nvim_buf_get_keymap(buf, "n"), vim.api.nvim_get_keymap("n") }) do
    for _, m in ipairs(maps) do
      if (ours == nil or m.callback ~= ours) and vim.startswith(vim.keycode(m.lhs), k) then
        return true
      end
    end
  end
  return false
end

-- The look key while our map of it is in `buf`, for the hint footer and the
-- key itself. A map of that key that the user made since wins: ours goes.
local function look_key(v, buf)
  local m = v.look_maps[buf]
  if not (m and buf_ok(buf)) then
    return nil
  end
  local here = false
  for _, km in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
    here = here or km.callback == m.fn
  end
  if here and user_map(buf, m.lhs, m.fn) then
    pcall(vim.keymap.del, "n", m.lhs, { buffer = buf })
    here = false
  end
  v.look_maps[buf] = here and m or nil
  return here and m.lhs or nil
end

local function footer(v)
  if not require("obelus.render").hints_shown() then
    return nil
  end
  local config = require("obelus.config")
  local segs = {}
  for _, k in ipairs({
    { "send", "<CR>", "send" },
    { "save", "<C-s>", "save" },
    { "cycle", "<Tab>", "history" },
    { "pin", "<M-b>", "bottom" },
  }) do
    segs[#segs + 1] = config.chat_hint(k[1], k[2], k[3])
  end
  local look = look_key(v, v.ibuf)
  if look then
    segs[#segs + 1] = config.pretty_key(look) .. " look"
  end
  if next(v.links or {}) then -- only while the conversation shows a link
    segs[#segs + 1] = "gx link (Neovim's gx)"
  end
  for _, k in ipairs(v.opts.keys or {}) do
    if type(k.desc) == "string" and k.desc ~= "" then
      segs[#segs + 1] = config.pretty_key(k[1]) .. " " .. k.desc
    end
  end
  segs[#segs + 1] = config.chat_hint("close", "q", "close")
  return #segs > 0 and { { " " .. table.concat(segs, " · ") .. " ", "ObelusThreadMeta" } } or nil
end

-- the reply box: over the reserved rows right after the history, never below
-- the window's bottom. A relative=win float's row counts from the text area,
-- under the winbar.
local function box_cfg(v)
  local bar = (require("obelus.config").options.render or {}).bar or "▎"
  local B = "ObelusInputBorder"
  local left = { bar, "ObelusInputBar" }
  local wi = vim.fn.getwininfo(v.win)[1] or {}
  local br = box_rows(v)
  local bottom = math.max(0, vim.api.nvim_win_get_height(v.win) - (wi.winbar or 0) - br)
  local row = bottom
  -- the text area's first screen row: for a bordered float getwininfo's winrow
  -- is its top border, so the interior starts one row below it
  local top = (wi.winrow or 0) + (wi.winbar or 0)
  local border = vim.api.nvim_win_get_config(v.win).border
  if type(border) == "table" and #border > 0 then
    local t = border[(1 % #border) + 1] -- the top edge (border[2]; a shorter list repeats)
    t = type(t) == "table" and t[1] or t
    top = top + ((t ~= nil and t ~= "") and 1 or 0)
  end
  local sp = vim.fn.screenpos(v.win, math.max(vim.api.nvim_buf_line_count(v.buf) - br + 1, 1), 1)
  if (sp.row or 0) > 0 and wi.winrow then
    row = math.max(0, math.min(sp.row - top, bottom))
  end
  local cfg = {
    relative = "win",
    win = v.win,
    anchor = "NW",
    row = row,
    col = 0,
    width = math.max(vim.api.nvim_win_get_width(v.win) - 2, 16),
    height = input_rows(v),
    border = { left, { "─", B }, { "╮", B }, { "│", B }, { "╯", B }, { "─", B }, left, left },
    title = { { M.LOOK.box_title, "ObelusInputHeader" } },
    title_pos = "left",
    zindex = require("obelus.config").z.INPUT,
  }
  local f = footer(v)
  if f then
    cfg.footer, cfg.footer_pos = f, "right"
  else
    cfg.footer = "" -- clears a footer set while hints were on
  end
  return cfg
end

local paint, finish

-- The handlers that can run at each key, also in the rest of the editor. The
-- first error in one switches its part off, with one message: it never comes
-- again at the next key. (Neovim drops only an on_key callback that throws,
-- with the whole trace, and runs an autocommand that throws again.)
local PARTS = {
  keys = "window keys and size commands in the reply box",
  moves = "a typed window move into the reply box, and a scroll in one command with a resize",
  height = "the reply box's height as you type",
  scroll = "following the bottom after a scroll",
  resize = "fitting the chat and its reply box after a resize",
  links = "a link's address in what you copy from the conversation",
}
local off = {}
local function switch_off(part, why)
  if off[part] then
    return
  end
  off[part] = true
  local text = ("obelus: off until Neovim restarts: %s (%s)"):format(PARTS[part], tostring(why):match("^[^\n]*"))
  vim.schedule(function()
    pcall(vim.notify, text, vim.log.levels.WARN)
  end)
end

local function guard(part, fn)
  return function(...)
    if not off[part] then
      local ok, err = pcall(fn, ...)
      if not ok then
        switch_off(part, err)
      end
    end
  end
end

local function in_box(v)
  return v.iwin == vim.api.nvim_get_current_win()
end

local function size_of(w)
  return { vim.api.nvim_win_get_width(w), vim.api.nvim_win_get_height(w) }
end

-- Only a changed box is re-placed: until the next redraw after
-- nvim_win_set_config, getwininfo() puts the box one parent offset too far
-- right, and a cursor plugin reading it then (smear-cursor) jumps there.
-- `size` is the box's real size then (Neovim may have made it smaller than
-- cfg): a box that has another one now was resized by something else.
local function place_box(v)
  if win_ok(v.iwin) and live(v) then
    local cfg, p = box_cfg(v), v.placed
    local here = vim.api.nvim_win_get_tabpage(v.iwin) == vim.api.nvim_win_get_tabpage(v.win)
    local same = here and p and p.win == v.iwin and vim.deep_equal(p.cfg, cfg)
    if same and vim.deep_equal(p.size, size_of(v.iwin)) then
      return
    end
    if pcall(vim.api.nvim_win_set_config, v.iwin, cfg) then
      v.placed = { win = v.iwin, cfg = cfg, size = size_of(v.iwin) }
    end
  end
end

-- Pin the history's last line to the window's bottom and park the cursor on
-- `content_row`, as panel._seat_bottom's `normal! zb` does, but with no keys:
-- keys run by a repaint (each progress tick while a reply streams) reach
-- every vim.on_key listener with the history current, and a cursor plugin
-- then re-reads the cursor.
-- the seated view's topline and topfill: the last line at the window's bottom
local function seated_top(v)
  local win, last = v.win, vim.api.nvim_buf_line_count(v.buf)
  local h = text_rows(win)
  -- the rows of lines `from`..last, without the rule (virt_lines above) of `from`
  local function rows(from)
    local fill = vim.api.nvim_win_text_height(win, { start_row = from - 1, end_row = from - 1 }).fill
    return vim.api.nvim_win_text_height(win, { start_row = from - 1, end_row = last - 1 }).all - fill, fill
  end
  local top = last
  while top > 1 and rows(top - 1) <= h do
    top = top - 1
  end
  local used, fill = rows(top)
  return top, math.max(0, math.min(fill, h - used)) -- as much of the top line's rule as fits
end

-- (a window too short for the reserved rows does not show `content_row`: the
-- cursor is parked on its top line, or Neovim would scroll up to the cursor)
local function seat(v, content_row)
  local top, topfill = seated_top(v)
  v.left = v.left and { topline = top, topfill = topfill }
  vim.api.nvim_win_call(v.win, function()
    vim.wo.scrolloff = 0
    vim.fn.winrestview({ topline = top, topfill = topfill, lnum = math.max(content_row, top), col = 0, curswant = 0 })
  end)
end

-- Neovim can scroll a window while its tab is entered, before any autocommand:
-- a following view goes back to where it was when its tab was left (v.left; a
-- repaint in between seats it, see seat). The cursor stays, if its line shows.
local function put_back(v)
  local left = v.left
  v.left = nil
  if not (left and v.follow) then
    return
  end
  vim.api.nvim_win_call(v.win, function()
    local view = vim.fn.winsaveview()
    if view.topline ~= left.topline or view.topfill ~= left.topfill then
      vim.fn.winrestview({ topline = left.topline, topfill = left.topfill, lnum = math.max(view.lnum, left.topline) })
    end
  end)
end

-- keys.band_scroll from the box: the history half a page up (dir < 0) or down,
-- never past the seated bottom, with no keys run (as seat) and the box keeping
-- its cursor and mode. Up stops following the bottom; reaching it follows again.
local function scroll(v, dir)
  if not live(v) then
    return
  end
  local win, last = v.win, vim.api.nvim_buf_line_count(v.buf)
  local function rows(a, b)
    return vim.api.nvim_win_text_height(win, { start_row = a - 1, end_row = b - 1 }).all
  end
  local h = text_rows(win)
  local half = math.max(1, math.floor(h / 2))
  local view = vim.api.nvim_win_call(win, vim.fn.winsaveview)
  local from, stop = view.topline, seated_top(v)
  local top = from
  if dir < 0 then
    while top > 1 and (top == from or rows(top - 1, from - 1) <= half) do
      top = top - 1
    end
  else
    while top < stop and (top == from or rows(from, top) <= half) do
      top = top + 1
    end
  end
  v.seating = true
  if dir > 0 and top >= stop then
    v.follow = true
    pcall(seat, v, math.max(last - box_rows(v), 1))
  else
    v.follow = false
    local bottom = top -- the last line shown whole from `top`
    while bottom < last and rows(top, bottom + 1) <= h do
      bottom = bottom + 1
    end
    local lnum = math.max(top, math.min(view.lnum, bottom, math.max(last - box_rows(v), 1)))
    pcall(vim.api.nvim_win_call, win, function()
      vim.fn.winrestview({ topline = top, topfill = 0, lnum = lnum, col = 0, curswant = 0 })
    end)
  end
  v.seating = false
  place_box(v)
end

-- keys.chat.pin: back to the bottom, followed again until the user scrolls up
local function pin(v)
  if live(v) then
    v.follow = true
    paint(v)
  end
end

-- Neovim sends every wincmd direction from a float (the box) to the previous
-- window (window.c: win_horz_neighbor, win_vert_neighbor). The box makes that
-- the window outside the view the user came from, not the history under it.
local function note_outside(v, w)
  if win_ok(w) and w ~= v.win and w ~= v.iwin and not is_float(w) then
    v.outside = w
  end
end

-- vim.on_key, set on the first open: the last key was a mouse key; a typed key
-- is being run (cleared on the next event-loop turn, after its command)
local by_mouse, typing = false, false

-- The keys that scroll a window up, as on_key gets them (also from :normal).
-- One pressed in a view's history is remembered (v.scrolled) until its command
-- is done, to tell a scroll that comes together with a resize (one map does
-- both, or the wheel turns as the terminal is resized): Neovim reports both at
-- once, as a resize. The wheel scrolls the window under the mouse.
local SCROLLS_UP, WHEEL = {}, {}
for _, k in ipairs({ "<C-Y>", "<C-U>", "<C-B>", "<PageUp>", "<kPageUp>", "<S-Up>" }) do
  SCROLLS_UP[vim.keycode(k)] = true
end
for _, k in ipairs({ "<ScrollWheelUp>", "<S-ScrollWheelUp>", "<C-ScrollWheelUp>" }) do
  SCROLLS_UP[vim.keycode(k)], WHEEL[vim.keycode(k)] = true, true
end

-- `win` is where a wincmd direction from `from` goes (as winnr("l") etc. there)
local function beside(from, win)
  if not win_ok(from) or is_float(from) then
    return false
  end
  return vim.api.nvim_win_call(from, function()
    for _, d in ipairs({ "h", "j", "k", "l" }) do
      if vim.fn.win_getid(vim.fn.winnr(d)) == win then
        return true
      end
    end
    return false
  end)
end

local function focus(v, where)
  if not live(v) then
    return
  end
  if where == "history" or not win_ok(v.iwin) then
    pcall(vim.cmd, "stopinsert")
    v.to_history = true -- the history's WinEnter does not send this on to the box
    vim.api.nvim_set_current_win(v.win)
    v.to_history = nil
    -- off the reserved rows, but never by scrolling (see seat)
    local top = (vim.fn.getwininfo(v.win)[1] or {}).topline or 1
    local last = math.max(vim.api.nvim_buf_line_count(v.buf) - box_rows(v), top)
    if vim.api.nvim_win_get_cursor(v.win)[1] > last then
      pcall(vim.api.nvim_win_set_cursor, v.win, { last, 0 })
    end
  else
    vim.api.nvim_set_current_win(v.iwin)
  end
end

-- The look of a view's windows: "plain" sets the plain namespaces of
-- thread.setup_highlights on them, "bubbles" Neovim's global one. A window
-- namespace hides 'winhighlight' (NVIM v0.12.6), so the box maps its window
-- groups in its own plain namespace, and a window given back to the global one
-- sets its 'winhighlight' again, or Neovim would not use it.
local function window_look(w, ns)
  local now = vim.api.nvim_get_hl_ns({ winid = w })
  local thread = require("obelus.thread")
  local ours = now == thread.PLAIN_NS or now == thread.PLAIN_BOX_NS
  if now == ns or (ns == 0 and not ours) then
    return
  end
  vim.api.nvim_win_set_hl_ns(w, ns)
  if ns == 0 then
    local winhl = vim.wo[w].winhighlight
    vim.wo[w].winhighlight = ""
    vim.wo[w].winhighlight = winhl
  end
end

local box_links -- the box's window groups, linked once in its plain namespace
local function apply_look(v)
  local thread = require("obelus.thread")
  local plain = v.look == "plain"
  if not box_links then
    box_links = true
    for _, pair in ipairs(vim.split(M.LOOK.box_winhl, ",", { plain = true })) do
      local from, to = pair:match("^(.-):(.*)$")
      vim.api.nvim_set_hl(thread.PLAIN_BOX_NS, from, { link = to })
    end
  end
  if live(v) then
    window_look(v.win, plain and thread.PLAIN_NS or 0)
  end
  if win_ok(v.iwin) then
    window_look(v.iwin, plain and thread.PLAIN_BOX_NS or 0)
  end
end

-- keys.chat.look and handle.set_look: this view's look, or the other one
local function set_look(v, look)
  v.look = look or (v.look == "plain" and "bubbles" or "plain")
  apply_look(v)
end

local function toggle_look(v)
  if not live(v) then
    return
  end
  set_look(v)
  local note = ""
  if v.look == "bubbles" and require("obelus.config").transparent() then
    note = " (the plain look of the session is on: no fills until it is off)"
  end
  vim.notify("obelus: chat look " .. v.look .. note, vim.log.levels.INFO)
end

local function toggle_maximize(v)
  if not live(v) then
    return
  end
  if v.restore then
    local r = v.restore
    v.restore = nil
    if r.cfg then
      pcall(vim.api.nvim_win_set_config, v.win, r.cfg)
    else
      pcall(vim.api.nvim_win_set_width, v.win, r.w)
      pcall(vim.api.nvim_win_set_height, v.win, r.h)
    end
  elseif is_float(v.win) then
    v.restore = { cfg = vim.api.nvim_win_get_config(v.win) }
    pcall(vim.api.nvim_win_set_config, v.win, {
      relative = "editor",
      row = 1,
      col = 2,
      width = math.max(40, vim.o.columns - 6),
      height = math.max(6, vim.o.lines - vim.o.cmdheight - 5),
    })
  else
    v.restore = { w = vim.api.nvim_win_get_width(v.win), h = vim.api.nvim_win_get_height(v.win) }
    pcall(vim.api.nvim_win_call, v.win, function()
      vim.cmd("wincmd _")
      vim.cmd("wincmd |")
    end)
  end
  paint(v)
end

-- <C-w>T (:wincmd T) opens the window's buffer in a new tab, closes the window
-- and only then fires TabNewEntered. `new_tab` is the new tab's window from
-- TabNew to TabNewEntered. A window that closes in between was moved there,
-- unless another autocommand closed it (a hook of :tab split can). This runs in
-- WinClosed, the last item of <stack>. Before it, each function or script that
-- called has its line, "function F[2]", and an autocommand has none (its words
-- are translated): one there is the hook.
local new_tab
local function moved_to(buf)
  local w = new_tab
  if not win_ok(w) or vim.api.nvim_win_get_buf(w) ~= buf then
    return
  end
  local items = vim.split(vim.fn.expand("<stack>"), "..", { plain = true })
  for i = 1, #items - 1 do
    if not items[i]:find("%[%d+%]$") then
      return
    end
  end
  return vim.api.nvim_win_get_tabpage(w) ~= vim.api.nvim_get_current_tabpage() and w or nil
end

-- A window command on the chat window, from its box: run in the history, as
-- its key there. The cursor is back in the box after it, unless the command
-- itself went to another window (x).
local function window_cmd(v, cmd, count)
  if not live(v) then
    return
  end
  v.to_history = true -- no redirect into the box on the way
  vim.api.nvim_set_current_win(v.win)
  local ok, err = pcall(vim.cmd, (count > 0 and count or "") .. "wincmd " .. cmd)
  v.to_history = nil
  paint(v) -- also moves the box to the chat window's new tab
  if live(v) and vim.api.nvim_get_current_win() == v.win then
    focus(v, "input")
  end
  if not ok then
    vim.api.nvim_echo({ { (tostring(err):gsub("^.-(E%d+:)", "%1")) } }, true, { err = true })
  end
end

-- The keys after <C-w> that Neovim refuses, or that move the box alone, in a
-- float. They have no map: one would hide, delay or be mixed up with the user's.
-- A map of theirs runs first. If none takes the keys, on_key gets the last one
-- just before Neovim runs it: the chat window is made current for that, so it
-- runs there, with its count. (The size keys are read and passed on: pass_size.)
local WINDOW_KEYS = {}
for _, k in ipairs({ "H", "J", "K", "L", "T", "r", "R", "x", "=", "<C-R>", "<C-X>" }) do
  WINDOW_KEYS[vim.keycode(k)] = k
end

-- The cursor is back in the box when that command is done, and before a key
-- typed ahead is looked up, unless the command itself went to another window (x).
local lent -- the view whose chat window is current for a key
local function give_back(ev)
  local v = lent
  lent = nil
  if v then
    v.to_history = nil
    local ok, err = pcall(paint, v) -- also moves the box to the chat window's new tab
    if not ok then
      switch_off("keys", err)
    end
    if live(v) and vim.api.nvim_get_current_win() == v.win then
      ok, err = pcall(focus, v, "input")
      if not ok then
        -- one message; the keys typed next must still be text in the box
        switch_off("keys", err)
        pcall(vim.api.nvim_set_current_win, v.iwin)
      end
      if ev.event == "CursorMoved" and in_box(v) then
        -- others may have had this event in the chat window, and Neovim sends no
        -- other one: a cursor plugin (smear-cursor) would stay there. The screen
        -- cursor is in the box first, as after focus() elsewhere.
        pcall(vim.api.nvim__redraw, { cursor = true, flush = true })
        pcall(vim.api.nvim_exec_autocmds, "CursorMoved", { buffer = v.ibuf, modeline = false })
      end
    end
  end
end

local function lend(v)
  if not (live(v) and require("obelus.config").chat_key("wincmd", "<C-w>")) then
    return false
  end
  v.to_history = true -- no redirect into the box on the way
  pcall(vim.api.nvim_set_current_win, v.win)
  if not live(v) or vim.api.nvim_get_current_win() ~= v.win then
    v.to_history = nil
    pcall(vim.api.nvim_set_current_win, v.iwin)
    return false
  end
  lent = v
  -- CursorMoved comes after each command, also with keys typed ahead, when
  -- another window is current; SafeState in case it is ignored
  local ok, err = pcall(vim.api.nvim_create_autocmd, { "CursorMoved", "SafeState" }, {
    group = v.group,
    once = true,
    nested = true, -- for WinEnter
    callback = give_back,
  })
  if not ok then -- nothing would give the cursor back
    lent, v.to_history = nil, nil
    pcall(vim.api.nvim_set_current_win, v.iwin)
    error(err, 0)
  end
  return true
end

-- Another keys.chat.wincmd than <C-w> needs maps in the box (the box is
-- current): to the plain <C-w> keys, so there is no function of ours to run. One
-- that a map of the user or the caller starts with or starts is left out; done
-- again each time Neovim waits for a key in the box.
local WINDOW_DESC = "obelus: window command on the chat window"
local function map_prefix(v)
  local prefix = require("obelus.config").chat_key("wincmd", "<C-w>")
  if not prefix or vim.keycode(prefix) == vim.keycode("<C-w>") then
    return
  end
  for _, k in pairs(WINDOW_KEYS) do
    local lhs, rhs = prefix .. k, "<C-W>" .. k
    local m = vim.fn.maparg(lhs, "n", false, true)
    if m.buffer == 1 and m.desc == WINDOW_DESC and m.rhs and vim.keycode(m.rhs) == vim.keycode(rhs) then
      vim.keymap.del("n", lhs, { buffer = v.ibuf })
    end
    if vim.fn.mapcheck(lhs, "n") == "" then
      vim.keymap.set("n", lhs, rhs, { buffer = v.ibuf, silent = true, desc = WINDOW_DESC })
    end
  end
end

-- The split windows of the current tab and their sizes.
local function layout_now()
  local l = { tree = vim.fn.winlayout(), sizes = {} }
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if not is_float(w) then
      l.sizes[w] = size_of(w)
    end
  end
  return l
end

local function send(v, text)
  local c = store().get(v.id)
  if not (c and live(v)) then
    return false
  end
  local from_box = text == nil
  text = from_box and box_text(v) or vim.trim(tostring(text))
  local stored = stored_unanswered(c)
  if text == "" and not stored then
    text = store().pending_you_text(c) or "" -- an empty box sends the record's pending draft
  end
  if text == "" and not stored then
    return false
  end
  if c.closed then
    vim.notify("obelus: this chat takes no more messages — " .. c.closed, vim.log.levels.WARN)
    if not from_box then
      save_draft(v, text) -- refused locally: the text stays as the draft
    end
    return false
  end
  if require("obelus").busy(v.id) then
    vim.notify("obelus: the agent is still replying — wait for it to finish", vim.log.levels.WARN)
    return false
  end
  if from_box then
    vim.api.nvim_buf_set_lines(v.ibuf, 0, -1, false, { "" })
  end
  v.follow = true
  v.awaiting = true -- until the send settles (see paint)
  if stored and (text == "" or text == stored.text) then
    require("obelus").dispatch(v.id) -- the stored turn, answered under its own turn_id
  else
    require("obelus").chat_send(v.id, text, "send")
  end
  paint(v)
  return true
end

-- keys.chat.look: mapped only in a buffer where the user has no map of that
-- key, and given up as soon as they make one (look_key): whenever Neovim
-- waits for a key in that buffer, on entering it and at each paint. A map
-- made by keys typed ahead of ours is found when ours runs: it goes, and the
-- key it returns is mapped again, so the user's map gets it as typed (count,
-- register, and the keys after it, in order).
local function look_map(v, buf)
  local lhs = require("obelus.config").chat_key("look", "gl")
  if not lhs or user_map(buf, lhs) then
    return
  end
  local fn = function()
    if look_key(v, buf) then
      -- a command, as a callback map is: it takes the count and register typed before it
      return ("<Cmd>lua require('obelus.chatview')._look_key(%d)<CR>"):format(buf)
    end
    return "<Ignore>" .. lhs -- mapped again: a right side that starts with its own key would not be
  end
  vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, silent = true, expr = true, remap = true })
  v.look_maps[buf] = { lhs = lhs, fn = fn }
  vim.api.nvim_create_autocmd({ "SafeState", "BufEnter" }, {
    group = v.group,
    buffer = buf,
    callback = function()
      if v.look_maps[buf] and not look_key(v, buf) and live(v) then
        place_box(v) -- the footer without the key
      end
    end,
  })
end

---The look key's own command (look_map), in the view that owns `buf`.
---@param buf integer
function M._look_key(buf)
  for _, v in ipairs(views) do
    if v.look_maps and v.look_maps[buf] then
      return toggle_look(v)
    end
  end
end

local URL_NS = vim.api.nvim_create_namespace("obelus_chat_link_urls")

-- The url marks of the titles: history row -> { { from, to, url } }, byte
-- columns of lines[row]. Neovim's gx (vim.ui._get_urls) takes every url mark
-- at the cursor, and a mark that ENDS at the cursor counts too. So where a
-- title starts right where another ends ([Left](l)[Right](r)), the first
-- one's mark ends at its last character's first byte instead: that
-- character still has it, and the next title's first character has only its
-- own. Pieces of one title side by side are one mark.
local function url_marks(links, lines)
  local out = {}
  for row, list in pairs(links) do
    local marks = {}
    local sorted = vim.deepcopy(list)
    table.sort(sorted, function(a, b)
      return a[1] < b[1]
    end)
    for _, l in ipairs(sorted) do
      local last = marks[#marks]
      if last and last[3] == l[3].url and last[2] == l[1] and last[4] == l[3] then
        last[2] = l[2]
      else
        marks[#marks + 1] = { l[1], l[2], l[3].url, l[3] }
      end
    end
    local line = lines[row] or ""
    for i, m in ipairs(marks) do
      local nxt = marks[i + 1]
      if nxt and nxt[1] == m[2] and m[2] > m[1] then
        m[2] = m[2] - 1 + vim.str_utf_start(line, m[2])
      end
      m[4] = nil
    end
    out[row] = marks
  end
  return out
end

-- A yank in the history gives a link back as Markdown, "[title](address)",
-- where it shows only its title. A title wrapped over rows stays one link. A
-- block-wise yank is left as it is.

-- The text of the last yank in buf, from its marks, as a register keeps it.
local function yanked_text(buf, linewise)
  local first, last = vim.api.nvim_buf_get_mark(buf, "["), vim.api.nvim_buf_get_mark(buf, "]")
  if linewise then
    return vim.api.nvim_buf_get_lines(buf, first[1] - 1, last[1], false)
  end
  local line = vim.api.nvim_buf_get_lines(buf, last[1] - 1, last[1], false)[1] or ""
  if last[2] >= #line then -- the end of the row is in it
    local text = vim.api.nvim_buf_get_text(buf, first[1] - 1, first[2], last[1] - 1, #line, {})
    text[#text + 1] = ""
    return text
  end
  local stop = last[2] + 1 + vim.str_utf_end(line, last[2] + 1)
  return vim.api.nvim_buf_get_text(buf, first[1] - 1, first[2], last[1] - 1, stop, {})
end

-- An append ("Ayy) leaves the old text and this yank in the register; ev
-- has both, and the type of the whole. Returns the old part (one string),
-- this yank's lines and whether it was line-wise, or nil when the register
-- does not end with the yanked text.
local function split_append(v, ev)
  local all = table.concat(ev.regcontents, "\n")
  local eol = ev.regcontents[#ev.regcontents] == ""
  for _, linewise in ipairs(ev.regtype == "V" and { true, false } or { false }) do
    local yank = yanked_text(v.buf, linewise)
    -- a character-wise yank through the end of its row (v$ with 'selection'
    -- inclusive) holds the row's line break, though '] is on its last character
    if not linewise and eol and yank[#yank] ~= "" then
      yank[#yank + 1] = ""
    end
    local mine = table.concat(yank, "\n")
    if #all >= #mine and all:sub(#all - #mine + 1) == mine then
      return all:sub(1, #all - #mine), yank, linewise
    end
  end
end

local function copy_links(v)
  local ev = vim.v.event
  if ev.operator ~= "y" or not ev.regtype or ev.regtype:sub(1, 1) == "\22" or not next(v.links or {}) then
    return
  end
  local first = vim.api.nvim_buf_get_mark(v.buf, "[")
  local reg, old, lines = ev.regname == "" and '"' or ev.regname, nil, nil
  local linewise = ev.regtype == "V"
  if reg:match("^%u$") then -- an append: rewrite only this yank, the tail
    old, lines, linewise = split_append(v, ev)
    if not old then
      return
    end
    reg = reg:lower()
  else
    lines = vim.deepcopy(ev.regcontents)
  end
  local frags = {} -- in order: { line k, from, to, link }
  for k, text in ipairs(lines) do
    local off = (k == 1 and not linewise) and first[2] or 0
    for _, l in ipairs(v.links[first[1] + k - 1] or {}) do
      local a, b = math.max(l[1] - off, 0), math.min(l[2] - off, #text)
      if a < b then
        frags[#frags + 1] = { k, a, b, l[3] }
      end
    end
  end
  if #frags == 0 then
    return
  end
  -- per line k, the pieces of titles in it: the title's own text with "\",
  -- "[" and "]" escaped again, "[" before its first piece and "](destination)"
  -- after its last one; put in from the right
  local edits = {} -- line k -> { { from, to, before, after } }
  for i, f in ipairs(frags) do
    edits[f[1]] = edits[f[1]] or {}
    table.insert(edits[f[1]], {
      f[2],
      f[3],
      (frags[i - 1] and frags[i - 1][4] == f[4]) and "" or "[",
      (frags[i + 1] and frags[i + 1][4] == f[4]) and "" or ("](" .. (f[4].dest or f[4].url) .. ")"),
    })
  end
  for k, list in pairs(edits) do
    table.sort(list, function(x, y)
      return x[1] > y[1]
    end)
    for _, e in ipairs(list) do
      local title = lines[k]:sub(e[1] + 1, e[2]):gsub("[%[%]\\]", "\\%0")
      lines[k] = lines[k]:sub(1, e[1]) .. e[3] .. title .. e[4] .. lines[k]:sub(e[2] + 1)
    end
  end
  if old then
    lines = vim.split(old .. table.concat(lines, "\n"), "\n", { plain = true })
  end
  vim.fn.setreg(reg, lines, ev.regtype)
end

local function map_keys(v, buf, box)
  local config = require("obelus.config")
  local o = { buffer = buf, nowait = true, silent = true }
  local function bind(modes, name, default, fn)
    local lhs = config.chat_key(name, default)
    if lhs then
      vim.keymap.set(modes, lhs, fn, o)
    end
  end
  local h = v.handle
  if box then
    bind("n", "send", "<CR>", function()
      send(v)
    end)
    bind({ "n", "i" }, "send_fast", "<M-CR>", function()
      send(v) -- no model choice here: the backend answers
    end)
    bind({ "n", "i" }, "save", "<C-s>", function()
      save_draft(v, box_text(v))
    end)
    for _, k in ipairs({ { "cycle", "<Tab>" }, { "cycle_back", "<S-Tab>" } }) do
      bind({ "n", "i" }, k[1], k[2], function()
        focus(v, "history")
      end)
    end
    bind("n", "close_esc", "<Esc>", function()
      focus(v, "history")
    end)
    bind({ "n", "i" }, "pin", "<M-b>", function()
      pin(v)
    end)
    -- read back while composing, as in the review panel's box
    local bs = (config.options.keys or {}).band_scroll
    for _, k in ipairs(type(bs) == "table" and { { bs.up, -1 }, { bs.down, 1 } } or {}) do
      if k[1] then
        vim.keymap.set({ "n", "i" }, k[1], function()
          scroll(v, k[2])
        end, o)
      end
    end
  else
    bind("n", "pin", "<M-b>", function()
      pin(v)
    end)
    for _, k in ipairs({ { "cycle", "<Tab>" }, { "cycle_back", "<S-Tab>" } }) do
      bind("n", k[1], k[2], function()
        focus(v, "input")
      end)
    end
    bind("n", "wrap", "W", function()
      if live(v) then
        vim.wo[v.win].wrap = not vim.wo[v.win].wrap
      end
    end)
  end
  bind("n", "maximize", "Z", function()
    toggle_maximize(v)
  end)
  look_map(v, buf)
  bind("n", "close", "q", function()
    h.close()
  end)
  for _, k in ipairs(v.opts.keys or {}) do
    vim.keymap.set(k.mode or "n", k[1], function()
      k[2](h)
    end, { buffer = buf, nowait = true, silent = true, desc = k.desc })
  end
end

-- The box's buffer, with its keys: made once, kept when its window moves.
local function box_buffer(v)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "obelus_reply"
  if v.opts.name then
    pcall(vim.api.nvim_buf_set_name, buf, v.opts.name .. " · reply")
  end
  local c = store().get(v.id)
  local stored = stored_unanswered(c)
  local pend = c and (store().pending_you_text(c) or (stored and stored.text))
  if pend and pend ~= "" then
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(pend, "\n"))
  end
  map_keys(v, buf, true)
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = v.group,
    buffer = buf,
    callback = guard("height", function()
      if input_rows(v) ~= v.rows then
        v.rows = input_rows(v)
        paint(v)
      end
    end),
  })
  vim.api.nvim_create_autocmd("WinEnter", {
    group = v.group,
    buffer = buf,
    callback = function()
      local iwin = v.iwin
      if vim.api.nvim_get_current_win() ~= iwin or not live(v) then
        return
      end
      map_prefix(v)
      v.layout = layout_now()
      local from = vim.fn.win_getid(vim.fn.winnr("#"))
      note_outside(v, from)
      local o = v.outside
      if from ~= o and win_ok(o) and vim.api.nvim_win_get_tabpage(o) == vim.api.nvim_get_current_tabpage() then
        -- entered from the history (Tab, a click): the previous window becomes
        -- the outside one, so a direction from the box goes there
        vim.cmd("noautocmd call win_gotoid(" .. o .. ")")
        vim.cmd("noautocmd call win_gotoid(" .. iwin .. ")")
      end
    end,
  })
  return buf
end

local function open_box(v)
  if win_ok(v.iwin) or not live(v) then
    return
  end
  v.ibuf = buf_ok(v.ibuf) and v.ibuf or box_buffer(v)
  v.iwin = vim.api.nvim_open_win(v.ibuf, false, vim.tbl_extend("force", box_cfg(v), { style = "minimal" }))
  local wo = vim.wo[v.iwin]
  wo.statuscolumn = "" -- no prompt sign
  wo.signcolumn = "no"
  wo.foldcolumn = "0"
  wo.number = false
  wo.wrap = true
  wo.linebreak = true
  wo.cursorline = false
  wo.conceallevel = 0
  wo.concealcursor = ""
  wo.winhighlight = M.LOOK.box_winhl
  wo.winblend = require("obelus.config").options.render.winblend or 0
  v.rows = input_rows(v)
  local iwin = v.iwin
  vim.api.nvim_create_autocmd("WinClosed", {
    group = v.group,
    pattern = tostring(iwin),
    once = true,
    callback = function()
      if v.ended or v.iwin ~= iwin then
        return
      end
      v.iwin = nil
      local to = moved_to(v.ibuf)
      if not to then
        save_draft(v, box_text(v), true) -- closed on its own: keep the text; the next paint reopens it
        v.ibuf = nil
        return
      end
      -- an unmapped :wincmd T moved the box alone: put it back, then move the
      -- chat window
      vim.schedule(function()
        if live(v) and win_ok(to) then
          -- (as a count, a tab's own number puts the new tab at the same place)
          local count = vim.api.nvim_tabpage_get_number(vim.api.nvim_win_get_tabpage(to))
          open_box(v)
          vim.api.nvim_set_current_win(v.iwin)
          vim.api.nvim_win_close(to, true)
          window_cmd(v, "T", count)
        end
      end)
    end,
  })
end

-- Size commands that the user gives in the box go to the chat window, and the
-- box fits that again. Only one that is certain to run is used: a plan is a list
-- of steps, each { axis = 1 (width) or 2 (height), how = "+", "-" or "=", n }
-- (no n: as much as fits), with the counts of its `moves` (H J K L). No text
-- that may not run is read (a string in a Lua function, a command line with
-- other commands), also if it fits: an API call changes the box the same way.
-- And the plan must explain how the box changed: whatever else sized the box is
-- undone by place_box, and never reaches the chat window.

-- the size that `plan` makes of `size`, never over `most` (nil: no limit)
local function sized(plan, size, most)
  local out = { size[1], size[2] }
  for _, step in ipairs(plan) do
    local n = step.n or math.huge
    if step.how ~= "=" then
      n = out[step.axis] + (step.how == "+" and n or -n)
    end
    out[step.axis] = math.max(math.min(n, most and most[step.axis] or n), 1)
  end
  return out
end

-- v.asked has, for each command since the last look, the plans it may be: two
-- for a count after a register, none for a command that cannot be read (then
-- nothing is passed on). Plans that would give the chat window different sizes
-- are a guess: it stays as it is.
local function pass_size(v)
  local p, asked, from = v.placed, not off.keys and v.asked, v.asked_size
  v.asked, v.moves, v.asked_size = nil, nil, nil
  if not (asked and live(v) and p and p.win == v.iwin and win_ok(v.iwin) and is_float(v.iwin)) then
    return
  end
  local plans = { {} }
  for _, may in ipairs(asked) do
    local longer = {}
    for _, plan in ipairs(plans) do
      for _, more in ipairs(may) do
        longer[#longer + 1] = vim.list_extend(vim.list_slice(plan), more)
      end
    end
    if #longer > 64 then
      return
    end
    plans = longer
  end
  -- Neovim keeps a float and its border on the screen, above the command line
  local most = { vim.o.columns - 2, vim.o.lines - vim.o.cmdheight - 2 }
  local now, chat = size_of(v.iwin), size_of(v.win)
  from = from or p.size
  local found, size
  for _, plan in ipairs(plans) do
    if #plan > 0 and vim.deep_equal(sized(plan, from, most), now) then
      local to = sized(plan, chat, most) -- (60 rows and all rows can be the same)
      if found and not vim.deep_equal(to, size) then
        return
      end
      found, size = found or plan, to
    end
  end
  for _, step in ipairs(found or {}) do
    local how = step.how == "=" and "" or step.how
    pcall(vim.api.nvim_win_call, v.win, function()
      vim.cmd((step.axis == 1 and "vertical " or "") .. "resize " .. how .. (step.n or ""))
    end)
  end
end

-- A command that may be any of `plans` (none: it cannot be read) is about to
-- run in a view's box. It is passed on when the box changed (WinResized), else
-- once it is done: 3<C-w>_ changes no box of three rows. The box is put right
-- then too: the size that Neovim last reported gives no WinResized again.
-- `main`: Neovim's main loop has it, so what came before is done. Then one that
-- can be read starts from the box's size now, whatever could not be read before
-- it (which-key's trigger, which feeds the key).
local function ask(v, plans, main)
  local unread = vim.iter(v.asked or {}):any(function(before)
    return #before == 0
  end)
  if unread and main and #plans > 0 and win_ok(v.iwin) then
    v.asked, v.moves, v.asked_size = nil, nil, size_of(v.iwin)
  end
  v.asked, v.moves = v.asked or {}, v.moves or {}
  table.insert(v.asked, plans)
  for _, plan in ipairs(plans) do
    for key, count in pairs(plan.moves) do
      local old = v.moves[key]
      v.moves[key] = (old == nil or old == count) and count
    end
  end
  local asked = v.asked
  vim.schedule(guard("keys", function()
    if v.asked == asked then
      pass_size(v)
      if #plans > 0 then
        paint(v)
      elseif live(v) and win_ok(v.iwin) and is_float(v.iwin) then
        place_box(v)
      end
    end
  end))
end

-- wincmd `key` with `count` (0: none), added to `plan`: true if it sizes or
-- moves a window
local WINCMD = { ["+"] = "+", ["-"] = "-", [">"] = "+", ["<"] = "-", ["_"] = "=", ["|"] = "=" }
local function add_wincmd(plan, key, count)
  local how = WINCMD[key]
  if how then
    local n = count > 0 and count or nil
    if how ~= "=" then
      n = n or 1
    end
    plan[#plan + 1] = { axis = key:find("[<>|]") and 1 or 2, how = how, n = n }
    return true
  elseif key:find("^[HJKL]$") then
    plan.moves[key] = count
    return true
  end
end

-- The plan of a command line with only size commands, or with one move, also in
-- an :execute of one plain string. Any other command can stop the line, skip
-- the rest or size a window itself: no plan. A range names a window (:3resize),
-- which Neovim sizes.
local function read_line(text, plan)
  plan = plan or { moves = {} }
  while true do
    local ok, c = pcall(vim.api.nvim_parse_cmd, text, {})
    if not ok then
      return
    end
    local arg = table.concat(c.args or {}, " ")
    local sign, n = arg:match("^([+-]?)(%d*)$")
    if c.cmd == "wincmd" then
      if not add_wincmd(plan, arg, c.count or 0) then
        return
      end
    elseif c.cmd == "resize" and sign and #(c.range or {}) == 0 then
      n = tonumber(n)
      if sign ~= "" then
        n = n or 0
      end
      plan[#plan + 1] = { axis = c.mods.vertical and 1 or 2, how = sign == "" and "=" or sign, n = n }
    else
      local run = c.cmd == "execute" and (arg:match("^'([^']*)'$") or arg:match('^"([^"\\]*)"$'))
      if not (run and read_line(run, plan)) then
        return
      end
    end
    if next(plan.moves) and (#plan > 0 or c.nextcmd ~= "") then
      return
    elseif c.nextcmd == "" then
      return plan
    end
    text = c.nextcmd
  end
end

-- The plan of the map `lhs` in `mode`: only a <Cmd> map has one, also at the end
-- of a chain of maps (<Plug>). What an expression or a Lua function runs is not
-- known (the keys that an expression gives are read as any others).
local function map_plan(lhs, mode, depth)
  local m = vim.fn.maparg(lhs, mode, false, true)
  if not m.rhs then
    return
  end
  local text = m.rhs:match("^<[Cc][Mm][Dd]>(.*)<[Cc][Rr]>$")
  if text then
    return read_line(text)
  end
  return m.noremap == 0 and depth < 5 and map_plan(m.rhs, mode, depth + 1) or nil
end

-- vim.on_key: the key is read by code (getcharstr: which-key reads the keys after
-- <C-w> so, and then feeds them) or run by it (:normal in a function). It is no
-- part of the command that Neovim's main loop is reading: there, vim._on_key has
-- no caller in Lua, and no script or autocommand is running.
-- vim._on_key is private to Neovim: if it is not what it was at the first open
-- (`key_source`), is not what called us, or has a caller that is no C function
-- (Neovim's core, or the API that code called), nothing can be told from it.
local key_source
local function check_key_source()
  if type(vim._on_key) ~= "function" then
    error("vim._on_key is missing in this Neovim", 0)
  end
  key_source = key_source or vim._on_key
  if vim._on_key ~= key_source then
    error("vim._on_key was replaced", 0)
  end
end

local function in_code()
  check_key_source()
  local level, found = 2, false
  while true do
    local info = debug.getinfo(level, "fS")
    if not info then
      break
    elseif found then
      if info.what ~= "C" then
        error("vim._on_key is called in another way in this Neovim", 0)
      end
      return true
    end
    found = info.func == key_source
    level = level + 1
  end
  if not found then
    error("vim._on_key does not call the key handlers in this Neovim", 0)
  end
  return vim.fn.expand("<stack>") ~= ""
end

-- vim.on_key, in a box: the plans of the command that `key` ends, if any. The
-- keys are the ones Neovim runs, so those of a map (5<C-w>+) are read as well,
-- and after <C-w> v:count is Neovim's own count, from both sides of it.
-- (After a register v:count can be a count before it, which Neovim drops.)
-- A <Cmd> or a Lua function of a map comes as one key, and `typed` is the map's.
-- `pending` is what a command still waits for: "w" after <C-w>, "g", "z" with
-- its digits, or "argument" (the key is a mark or a character) or "register".
local CTRL_W, COMMAND, LUA = vim.keycode("<C-w>"), vim.keycode("<Cmd>"), "\128\253g"
local pending, registered = "", false
local function key_plans(key, typed)
  local was, register = pending, registered or pending == "register"
  pending, registered = "", false
  local mode = vim.api.nvim_get_mode().mode
  if key == COMMAND or key == LUA then
    local maps = mode:find("^[vV\22]") and "x" or mode:find("^n") and not mode:find("^no") and "n"
    return { key == COMMAND and maps and map_plan(vim.fn.keytrans(typed), maps, 1) or nil, lua = key == LUA }
  elseif not mode:find("^[nvV\22]") or mode:find("^no") or was == "argument" then
    return
  elseif was == "register" then
    registered = true
  elseif was == "g" then
    pending = key:find("^['`r]$") and "argument" or ""
  elseif was == "w" then
    if key:find("^%d$") then
      pending, registered = "w", register
    elseif key == "g" then
      pending = "argument"
    else
      local plans = { { moves = {} }, register and vim.v.count > 0 and { moves = {} } or nil }
      for i, plan in ipairs(plans) do
        if not add_wincmd(plan, key, i == 1 and vim.v.count or 0) then
          return
        end
      end
      return plans
    end
  elseif was ~= "" then -- z, zu{key}, z{height}<CR>
    local n = tonumber(was:sub(2))
    if key:find("^%d$") then
      pending = was .. key
    elseif key == "u" and not n then
      pending = "argument"
    elseif key == "\r" and n then
      return { { { axis = 2, how = "=", n = n }, moves = {} } }
    end
  elseif key:find("^%d$") then
    registered = register
  elseif key == CTRL_W then
    pending, registered = "w", register
  elseif key == "g" or key == "z" then
    pending = key
  elseif key == '"' then
    pending = "register"
  elseif #key == 1 and ("fFtTrm[]'`@"):find(key, 1, true) then
    pending = "argument"
  elseif key == "q" and vim.fn.reg_recording() == "" or mode:find("^[vV\22]") and key:find("^[ia]$") then
    pending = "argument"
  end
end

-- An unmapped :wincmd H, J, K or L made the box a split at that edge: float it
-- again, give the windows their sizes back and move the chat window instead, if
-- the count is certain (it was read, and all that ran with it could be).
local function refloat(v)
  if not (live(v) and win_ok(v.iwin)) or is_float(v.iwin) then
    return
  end
  local kind, leaves = unpack(vim.fn.winlayout())
  local edge
  if kind ~= "leaf" then
    local box = { "leaf", v.iwin }
    if vim.deep_equal(leaves[1], box) then
      edge = kind == "row" and "H" or "K"
    elseif vim.deep_equal(leaves[#leaves], box) then
      edge = kind == "row" and "L" or "J"
    end
  end
  local was = v.layout
  v.placed = nil
  place_box(v)
  if was and vim.deep_equal(vim.fn.winlayout(), was.tree) then
    for _ = 1, 2 do -- twice: a neighbour not yet put back can limit a size
      for w, size in pairs(was.sizes) do
        pcall(vim.api.nvim_win_set_width, w, size[1])
        pcall(vim.api.nvim_win_set_height, w, size[2])
      end
    end
  end
  if edge and vim.api.nvim_get_current_win() == v.iwin then
    local count = not off.keys and (v.moves or {})[edge]
    for _, plans in ipairs(v.asked or {}) do
      count = #plans > 0 and count
    end
    if count then
      window_cmd(v, edge, count)
    elseif not off.keys then
      vim.notify("obelus: chat not moved: type :wincmd " .. edge .. ", or use its key", vim.log.levels.WARN)
    end
  end
end

-- Repaint one view: header, the turns (in-house formatter), the reserved rows
-- under the reply box; then follow the bottom and seat the box.
function paint(v)
  if not live(v) then
    return
  end
  local c = store().get(v.id)
  if not c then
    return
  end
  open_box(v)
  -- a send that settled without an answer (error, cancel, invalidation) left
  -- its message as the record's draft, with its turn_id: back into the box, so
  -- <CR> (or h.send()) retries it under the same turn_id
  if v.awaiting and not c.dispatching then
    v.awaiting = nil
    local pend = store().pending_you_text(c)
    if pend and pend ~= "" and buf_ok(v.ibuf) and box_text(v) == "" then
      vim.api.nvim_buf_set_lines(v.ibuf, 0, -1, false, vim.split(pend, "\n"))
    end
  end
  local panel = require("obelus.panel")
  local width = vim.api.nvim_win_get_width(v.win)
  local lines, decos = {}, {}
  local function push(text, deco)
    lines[#lines + 1] = text
    decos[#lines] = deco
  end
  local header = vim.list_extend(vim.deepcopy(v.header), c.closed and { c.closed } or {})
  for _, l in ipairs(header) do
    push(l, { segs = { { 0, #l, M.LOOK.header_hl } } })
  end
  local tail = c.turns and c.turns[#c.turns]
  local failed = tail and tail.author == "you" and not tail.committed and tail.turn_id ~= nil
  failed = failed and tail._api_sent_text == tail.text
  local rows = require("obelus.thread").build(c, width - 1, {
    markdown = true,
    rules = true,
    with_code = false,
    -- the draft is in the box; a SUBMITTED one that got no answer (a failed
    -- turn) also stays in the history, marked "· draft", above what failed
    hide_draft = not failed,
    live = require("obelus.jobs").live(c),
    spinner = require("obelus.progress").frame(),
    standalone = true,
    wrap_meta = true, -- a long error or notice wraps, never cut at the width
    link_titles = true, -- a link shows its title; its address is in a url mark
  })
  local agent = v.opts.agent_name or M.LOOK.agent_name
  for _, row in ipairs(agent and rows or {}) do
    for _, ch in ipairs(row.chunks or {}) do
      if ch.role == "header" and ch[1] == "agent ↩" then
        ch[1] = agent
      end
    end
  end
  v.links = {} -- history row -> { { from, to, link } }: the titles' byte columns
  for _, e in ipairs(panel._rows_to_chat(rows, { external = false, renderer = M.LOOK.formatter })) do
    push(e.text, e.deco)
    v.links[#lines] = e.links
  end
  local br = box_rows(v)
  for k = 1, br do
    push("", k == 1 and { rule = { char = "┄", reply = false } } or {})
  end
  if buf_ok(v.ibuf) then
    vim.bo[v.ibuf].modifiable = c.closed == nil -- a closed chat takes no more text
  end
  vim.bo[v.buf].modifiable = true
  vim.api.nvim_buf_set_lines(v.buf, 0, -1, false, lines)
  vim.bo[v.buf].modifiable = false
  panel._decorate(decos, v.buf, v.win)
  -- each title carries its address as a url mark: Neovim's own gx opens it
  -- (|vim.ui.open()|), and a gx of the user's, global or in this buffer, is
  -- theirs as in any buffer: the view maps no gx
  vim.api.nvim_buf_clear_namespace(v.buf, URL_NS, 0, -1)
  for row, marks in pairs(url_marks(v.links, lines)) do
    for _, m in ipairs(marks) do
      vim.api.nvim_buf_set_extmark(v.buf, URL_NS, row - 1, m[1], { end_col = m[2], url = m[3] })
    end
  end
  apply_look(v) -- also on a window or box that the view has taken since
  if v.follow then
    v.seating = true
    pcall(seat, v, math.max(#lines - br, 1))
    v.seating = false
  end
  place_box(v)
end

local function apply_window(v)
  for k, val in pairs(M.WINOPTS) do
    pcall(function()
      vim.wo[v.win][k] = val
    end)
  end
  vim.wo[v.win].statuscolumn = "%!v:lua.require'obelus.panel'.statuscol(" .. v.buf .. ")"
  local title = v.opts.title
  if title then
    if is_float(v.win) then
      pcall(vim.api.nvim_win_set_config, v.win, { title = { { M.LOOK.title(title), M.LOOK.title_hl } } })
    else
      vim.wo[v.win].winbar = M.LOOK.title(title)
    end
  end
end

local function watch_window(v)
  local win = v.win
  vim.api.nvim_create_autocmd("WinClosed", {
    group = v.group,
    pattern = tostring(win),
    once = true,
    callback = function()
      if v.win ~= win then
        return
      end
      local to = moved_to(v.buf)
      if not to then
        return finish(v, "window", false)
      end
      v.win, v.restore, v.left = to, nil, nil
      pcall(vim.api.nvim_clear_autocmds, { group = v.group, event = "WinScrolled", pattern = tostring(win) })
      watch_window(v)
      vim.schedule(function()
        paint(v) -- moves the box to the new tab too
      end)
    end,
  })
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = v.group,
    pattern = tostring(win),
    callback = guard("scroll", function()
      if v.win == win and not v.seating and live(v) then
        local wi = vim.fn.getwininfo(win)[1]
        local bottom = wi ~= nil and (wi.botline or 0) >= vim.api.nvim_buf_line_count(v.buf)
        local ev = (vim.v.event or {})[tostring(win)] or {}
        if (ev.width or 0) == 0 and (ev.height or 0) == 0 then
          -- follow the bottom until the user scrolls up, again once back down
          v.follow = bottom
        elseif bottom and wi.topline == 1 then
          v.follow = true -- all of it shows: nothing is scrolled up
        end -- else resized, which is no scroll (see WinResized)
        v.scrolled = nil
        place_box(v)
      end
    end),
  })
end

-- End a view (once): keep the box text as the record's draft, close the box,
-- close the caller's window when `close_win`, then tell the caller.
function finish(v, reason, close_win)
  if v.ended then
    return
  end
  if buf_ok(v.ibuf) then
    save_draft(v, box_text(v), true)
  end
  v.ended = true
  for i, x in ipairs(views) do
    if x == v then
      table.remove(views, i)
      break
    end
  end
  pcall(vim.api.nvim_del_augroup_by_id, v.group)
  require("obelus.panel")._clear_bars(v.buf)
  if win_ok(v.win) then
    pcall(window_look, v.win, 0) -- a window that stays has no look of the view
  end
  if win_ok(v.iwin) then
    pcall(vim.api.nvim_win_close, v.iwin, true)
  end
  if close_win and win_ok(v.win) then
    if not pcall(vim.api.nvim_win_close, v.win, true) and win_ok(v.win) then
      pcall(vim.api.nvim_win_set_buf, v.win, vim.api.nvim_create_buf(true, false)) -- the last window stays
    end
  end
  if buf_ok(v.buf) and vim.fn.bufwinid(v.buf) == -1 then
    pcall(vim.api.nvim_buf_delete, v.buf, { force = true })
  end
  if v.opts.on_close then
    pcall(v.opts.on_close, v.handle, reason)
  end
end

local function view_of(pred)
  for _, v in ipairs(views) do
    if pred(v) then
      return v
    end
  end
end

local function make_handle(v)
  local h = {}
  function h.valid()
    return live(v)
  end
  function h.win()
    return live(v) and v.win or nil
  end
  function h.bufs()
    return { history = v.buf, input = buf_ok(v.ibuf) and v.ibuf or nil }
  end
  function h.focus(where)
    focus(v, where == "history" and "history" or "input")
  end
  function h.refresh()
    if not live(v) then
      return false
    end
    local ok = require("obelus.api")._sync_chat(v.id) ~= nil
    paint(v)
    return ok
  end
  function h.set_header(list)
    v.header = lines_of(list)
    paint(v)
  end
  function h.set_draft(text)
    if not live(v) then
      return
    end
    text = tostring(text or "")
    open_box(v)
    if buf_ok(v.ibuf) then
      local was = vim.bo[v.ibuf].modifiable
      vim.bo[v.ibuf].modifiable = true
      vim.api.nvim_buf_set_lines(v.ibuf, 0, -1, false, vim.split(text, "\n"))
      vim.bo[v.ibuf].modifiable = was
    end
    save_draft(v, vim.trim(text))
    paint(v)
  end
  function h.send(text)
    return send(v, text)
  end
  function h.close()
    finish(v, "user", true)
  end
  function h.look()
    return v.look
  end
  function h.set_look(look)
    vim.validate("look", look, function(l)
      return l == nil or l == "plain" or l == "bubbles"
    end, '"plain", "bubbles" or nil')
    if live(v) then
      set_look(v, look)
    end
    return v.look
  end
  return h
end

---Open (or reuse) the view of chat record `id` in `opts.win` (api.open_chat
---validated both).
function M.open(id, opts)
  if not group then
    group = vim.api.nvim_create_augroup("obelus_chatview", { clear = true })
    vim.api.nvim_create_autocmd("WinResized", {
      group = group,
      callback = guard("resize", function()
        for _, v in ipairs(vim.list_slice(views)) do
          refloat(v)
          pass_size(v)
          if v.scrolled and live(v) and (vim.fn.getwininfo(v.win)[1].topline or 1) < seated_top(v) then
            v.follow = false -- a scroll came with the resize, in one command: keep its view
          end
          v.scrolled = nil
          paint(v)
          if in_box(v) then
            v.layout = layout_now()
          end
        end
      end),
    })
    vim.api.nvim_create_autocmd({ "TabNew", "TabNewEntered" }, {
      group = group,
      callback = function(ev)
        new_tab = ev.event == "TabNew" and vim.api.nvim_get_current_win() or nil
      end,
    })
    vim.api.nvim_create_autocmd({ "TabLeave", "TabEnter" }, {
      group = group,
      callback = function(ev)
        for _, v in ipairs(views) do
          if live(v) and vim.api.nvim_win_get_tabpage(v.win) == vim.api.nvim_get_current_tabpage() then
            if ev.event == "TabLeave" then
              v.left = vim.api.nvim_win_call(v.win, vim.fn.winsaveview)
            else
              put_back(v)
              place_box(v)
            end
          end
        end
      end,
    })
    local idle = guard("keys", function()
      local v = view_of(in_box)
      if v and live(v) then
        check_key_source() -- without it, box_key may not be called at all
        if vim.api.nvim_get_mode().mode == "n" then
          map_prefix(v)
        end
      end
    end)
    vim.api.nvim_create_autocmd("SafeState", {
      group = group,
      callback = function()
        new_tab = nil -- its command is over (TabNewEntered can be ignored)
        idle()
      end,
    })
    vim.api.nvim_create_autocmd("CmdlineLeave", {
      group = group,
      pattern = ":",
      callback = guard("keys", function()
        local v = view_of(in_box)
        if v and not vim.v.event.abort then
          ask(v, { read_line(vim.fn.getcmdline()) })
        end
      end),
    })
    guard("keys", check_key_source)()
    local box_key = guard("keys", function(key, typed)
      local boxed = view_of(in_box)
      if not boxed then
        pending, registered = "", false
      elseif not in_code() then
        -- a :normal can run the key, in a command line or a <Cmd> that could not
        -- be read and is not done; but then nothing was typed for it (one in a
        -- Lua function is seen by in_code)
        local main = typed ~= ""
          or not vim.iter(boxed.asked or {}):any(function(before)
            return #before == 0 and not before.lua
          end)
        local window_key = pending == "w" and WINDOW_KEYS[key] and vim.api.nvim_get_mode().mode == "n"
        local plans = key_plans(key, typed)
        local is_lent = window_key and main and lend(boxed)
        if plans and not is_lent then
          ask(boxed, plans, main)
        end
      end
    end)
    local any_key = guard("moves", function(key, typed)
      by_mouse = key:byte(1) == 0x80 and vim.fn.keytrans(key):find("Mouse", 1, true) ~= nil
      if SCROLLS_UP[key] then
        local win = WHEEL[key] and vim.fn.getmousepos().winid or vim.api.nvim_get_current_win()
        for _, v in ipairs(views) do
          if v.win == win then
            v.scrolled = true
            vim.schedule(function()
              v.scrolled = nil -- its command is done: a later resize is only that
            end)
          end
        end
      end
      if typed ~= nil and typed ~= "" and not typing then
        typing = true
        vim.schedule(function()
          typing = false
        end)
      end
    end)
    -- the next key that the main loop reads gives the cursor back first, so a key
    -- typed ahead never waits for CursorMoved or SafeState (both can be ignored)
    local take_back = guard("keys", function()
      if lent and not in_code() then
        give_back({ event = "key" })
      end
    end)
    vim.on_key(function(key, typed)
      take_back()
      if lent and off.keys then -- an error switched the keys off while lent
        pcall(give_back, { event = "key" })
      end
      box_key(key, typed)
      any_key(key, typed)
    end, vim.api.nvim_create_namespace("obelus_chatview_mouse"))
  end
  local win = opts.win
  local v = view_of(function(x)
    return x.id == id
  end)
  if v and not live(v) then
    finish(v, "window", false)
    v = nil
  end
  local other = view_of(function(x)
    return x.id ~= id and x.win == win
  end)
  if other then
    finish(other, "replaced", false)
  end
  if v then -- the same chat again: reuse the view, moved to `win` when it differs
    v.opts = vim.tbl_extend("force", v.opts, opts)
    v.look = opts.look or v.look
    if opts.header then
      v.header = lines_of(opts.header)
    end
    if win ~= v.win then
      local old = v.win
      vim.api.nvim_win_set_buf(win, v.buf)
      v.win = win
      local blank = vim.api.nvim_create_buf(false, true)
      vim.bo[blank].bufhidden = "wipe"
      pcall(vim.api.nvim_win_set_buf, old, blank) -- the old window stays, empty
      pcall(window_look, old, 0)
      pcall(vim.api.nvim_clear_autocmds, { group = v.group, pattern = tostring(old) })
      watch_window(v)
    end
    for _, k in ipairs(opts.keys or {}) do
      vim.keymap.set(k.mode or "n", k[1], function()
        k[2](v.handle)
      end, { buffer = v.buf, nowait = true, silent = true, desc = k.desc })
    end
  else
    seq = seq + 1
    v = { id = id, win = win, opts = opts, header = lines_of(opts.header), follow = true, look_maps = {} }
    v.look = opts.look or M.LOOK.look
    v.group = vim.api.nvim_create_augroup("obelus_chatview_" .. seq, { clear = true })
    v.handle = make_handle(v)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].swapfile = false
    vim.bo[buf].filetype = "markdown"
    pcall(vim.treesitter.stop, buf) -- the in-house formatter alone colours it
    require("obelus.panel")._rm_quarantine(buf)
    if opts.name then
      pcall(vim.api.nvim_buf_set_name, buf, opts.name)
    end
    v.buf = buf
    vim.api.nvim_win_set_buf(win, buf)
    views[#views + 1] = v
    map_keys(v, buf, false)
    watch_window(v)
    vim.api.nvim_create_autocmd("BufWipeout", {
      group = v.group,
      buffer = buf,
      callback = function()
        finish(v, "window", false)
      end,
    })
    vim.api.nvim_create_autocmd("TextYankPost", {
      group = v.group,
      buffer = buf,
      callback = guard("links", function()
        copy_links(v)
      end),
    })
    -- entered by a typed key from the window beside the view (a wincmd
    -- direction, whatever key runs it): on to the box once that key's command
    -- is done. A mouse click, focus("history") (Tab) and a plugin setting the
    -- window stay in the history; so does a key's command that then uses the
    -- history window (:terminal, a split, another buffer)
    vim.api.nvim_create_autocmd("WinEnter", {
      group = v.group,
      buffer = buf,
      callback = function()
        local win = v.win
        if vim.api.nvim_get_current_win() ~= win or not live(v) then
          return
        end
        local from = vim.fn.win_getid(vim.fn.winnr("#"))
        if from == v.iwin or from == win then
          return
        end
        note_outside(v, from)
        if v.to_history or by_mouse or not typing or not win_ok(v.iwin) or not beside(from, win) then
          return
        end
        vim.schedule(function()
          local still = live(v) and v.win == win and vim.api.nvim_get_current_win() == win
          if still and win_ok(v.iwin) and vim.api.nvim_get_mode().mode == "n" then
            focus(v, "input")
            -- the screen cursor into the box now: a cursor plugin reading it
            -- before the next redraw would add the box's offset to the
            -- history's cursor (smear-cursor: far right). :redraw leaves it.
            pcall(vim.api.nvim__redraw, { cursor = true, flush = true })
          end
        end)
      end,
    })
  end
  apply_window(v)
  v.follow = true
  local cur = vim.api.nvim_get_current_win()
  note_outside(v, (cur == v.win or cur == v.iwin) and vim.fn.win_getid(vim.fn.winnr("#")) or cur)
  paint(v)
  local where = opts.focus == nil and "input" or opts.focus
  if where then
    focus(v, where)
  end
  return v.handle
end

---Repaint every open view (render.refresh_dynamic: the progress tick).
function M.refresh()
  for _, v in ipairs(vim.list_slice(views)) do
    paint(v)
  end
end

---progress.start: true when every record of a job is a chat view's (the view
---shows its own "thinking…" row, so the job never counts in the corner).
function M._owns(comments)
  for _, c in ipairs(comments or {}) do
    if not c.standalone then
      return false
    end
  end
  return comments ~= nil and #comments > 0
end

---api.lua, when backend `name` is replaced or unregistered: its views close.
function M._on_detach(name)
  for _, v in ipairs(vim.list_slice(views)) do
    local c = store().get(v.id)
    if not c or c.backend == name then
      finish(v, "backend", true)
    end
  end
end

---api.lua, after a store reload: every open view reads get_chat again and
---repaints; the window and the draft stay.
function M._on_reload()
  local api = require("obelus.api")
  for _, v in ipairs(vim.list_slice(views)) do
    api._sync_chat(v.id)
    paint(v)
  end
end

return M
