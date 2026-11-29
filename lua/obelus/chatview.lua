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
  box_rows = { min = 3, max = 10 },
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
local group -- the global augroup (WinResized), made on the first open

local function store()
  return require("obelus.store")
end

local function win_ok(w)
  return w ~= nil and vim.api.nvim_win_is_valid(w)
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

-- the box's rows: its text's screen height (wrapped lines count), clamped
local function input_rows(v)
  local n = M.LOOK.box_rows.min
  if win_ok(v.iwin) then
    n = vim.api.nvim_win_text_height(v.iwin, {}).all
  elseif buf_ok(v.ibuf) then
    n = vim.api.nvim_buf_line_count(v.ibuf)
  end
  return math.max(M.LOOK.box_rows.min, math.min(n, M.LOOK.box_rows.max))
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

-- Only a changed box is re-placed: until the next redraw after
-- nvim_win_set_config, getwininfo() puts the box one parent offset too far
-- right, and a cursor plugin reading it then (smear-cursor) jumps there.
local function place_box(v)
  if win_ok(v.iwin) and live(v) then
    local cfg = box_cfg(v)
    if v.placed and v.placed.win == v.iwin and vim.deep_equal(v.placed.cfg, cfg) then
      return
    end
    if pcall(vim.api.nvim_win_set_config, v.iwin, cfg) then
      v.placed = { win = v.iwin, cfg = cfg }
    end
  end
end

-- Pin the history's last line to the window's bottom and park the cursor on
-- `content_row`, as panel._seat_bottom's `normal! zb` does, but with no keys:
-- keys run by a repaint (each progress tick while a reply streams) reach
-- every vim.on_key listener with the history current, and a cursor plugin
-- then re-reads the cursor.
local function text_rows(win)
  return (vim.fn.getwininfo(win)[1] or {}).height or vim.api.nvim_win_get_height(win)
end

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

local function seat(v, content_row)
  local top, topfill = seated_top(v)
  vim.api.nvim_win_call(v.win, function()
    vim.wo.scrolloff = 0
    vim.fn.winrestview({ topline = top, topfill = topfill, lnum = content_row, col = 0, curswant = 0 })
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
    local last = math.max(vim.api.nvim_buf_line_count(v.buf) - box_rows(v), 1)
    if vim.api.nvim_win_get_cursor(v.win)[1] > last then
      pcall(vim.api.nvim_win_set_cursor, v.win, { last, 0 })
    end
  else
    vim.api.nvim_set_current_win(v.iwin)
  end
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
  bind("n", "close", "q", function()
    h.close()
  end)
  for _, k in ipairs(v.opts.keys or {}) do
    vim.keymap.set(k.mode or "n", k[1], function()
      k[2](h)
    end, { buffer = buf, nowait = true, silent = true, desc = k.desc })
  end
end

local function open_box(v)
  if win_ok(v.iwin) or not live(v) then
    return
  end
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
  v.ibuf = buf
  v.iwin = vim.api.nvim_open_win(buf, false, vim.tbl_extend("force", box_cfg(v), { style = "minimal" }))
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
  map_keys(v, buf, true)
  v.rows = input_rows(v)
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = v.group,
    buffer = buf,
    callback = function()
      if input_rows(v) ~= v.rows then
        v.rows = input_rows(v)
        paint(v)
      end
    end,
  })
  local iwin = v.iwin
  vim.api.nvim_create_autocmd("WinEnter", {
    group = v.group,
    buffer = buf,
    callback = function()
      if vim.api.nvim_get_current_win() ~= iwin or not live(v) then
        return
      end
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
  vim.api.nvim_create_autocmd("WinClosed", {
    group = v.group,
    pattern = tostring(iwin),
    once = true,
    callback = function()
      if not v.ended and v.iwin == iwin then
        save_draft(v, box_text(v), true) -- closed on its own: keep the text; the next paint reopens it
        v.iwin, v.ibuf = nil, nil
      end
    end,
  })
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
  })
  local agent = v.opts.agent_name or M.LOOK.agent_name
  for _, row in ipairs(agent and rows or {}) do
    for _, ch in ipairs(row.chunks or {}) do
      if ch.role == "header" and ch[1] == "agent ↩" then
        ch[1] = agent
      end
    end
  end
  for _, e in ipairs(panel._rows_to_chat(rows, { external = false, renderer = M.LOOK.formatter })) do
    push(e.text, e.deco)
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
      if v.win == win then
        finish(v, "window", false)
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinScrolled", {
    group = v.group,
    pattern = tostring(win),
    callback = function()
      if v.win == win and not v.seating and live(v) then
        -- follow the bottom until the user scrolls up, again once back down
        local wi = vim.fn.getwininfo(win)[1]
        v.follow = wi ~= nil and (wi.botline or 0) >= vim.api.nvim_buf_line_count(v.buf)
        place_box(v)
      end
    end,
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
  return h
end

---Open (or reuse) the view of chat record `id` in `opts.win` (api.open_chat
---validated both).
function M.open(id, opts)
  if not group then
    group = vim.api.nvim_create_augroup("obelus_chatview", { clear = true })
    vim.api.nvim_create_autocmd("WinResized", {
      group = group,
      callback = function()
        for _, v in ipairs(vim.list_slice(views)) do
          paint(v)
        end
      end,
    })
    vim.on_key(function(key, typed)
      by_mouse = key:byte(1) == 0x80 and vim.fn.keytrans(key):find("Mouse", 1, true) ~= nil
      if typed ~= nil and typed ~= "" and not typing then
        typing = true
        vim.schedule(function()
          typing = false
        end)
      end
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
    v = { id = id, win = win, opts = opts, header = lines_of(opts.header), follow = true }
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
