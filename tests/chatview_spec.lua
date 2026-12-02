-- obelus.api.open_chat: a backend chat in a window the caller made (obelus.chatview).
-- An invented in-memory backend ("talk"); no CLI, no network.
T.describe("chatview")

local api = require("obelus.api")
local claims = require("obelus.claims")

local function clear_backends()
  for _, name in ipairs(api.backends()) do
    api.unregister_backend(name)
  end
end

-- B.chats is the backend's "database" (id -> chat); B.sends every transport.send
-- with its emit; B.reasons every cancel reason.
local function talk_backend()
  local B = { chats = {}, sends = {}, reasons = {}, reads = 0 }
  B.spec = {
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
      create = function() end,
      update = function() end,
      delete = function() end,
      resolve = function() end,
      get_chat = function(id)
        B.reads = B.reads + 1
        return vim.deepcopy(B.chats[id])
      end,
    },
    transport = {
      send = function(req, emit)
        B.sends[#B.sends + 1] = { req = req, emit = emit }
        return function(info)
          B.reasons[#B.reasons + 1] = info.reason
        end
      end,
    },
  }
  return B
end

local function setup(opts)
  local ctx = T.fresh(opts)
  clear_backends()
  claims._dir = vim.fn.tempname() .. "/claims"
  claims._reset()
  vim.cmd("silent! only")
  vim.cmd("enew")
  local B = talk_backend()
  B.chats["s1"] = {
    id = "s1",
    turns = {
      { author = "you", text = "what is a base case?", turn_id = "u1" },
      { author = "agent", text = "The input you answer **without** recursing." },
    },
  }
  api.register_backend(B.spec)
  ctx.B = B
  return ctx
end

local function with_chat(opts, fn)
  local ctx = setup(opts)
  local ok, err = pcall(fn, ctx)
  clear_backends()
  vim.cmd("silent! only")
  vim.cmd("enew")
  if not ok then
    error(err, 0)
  end
end

local function vsplit()
  vim.cmd("vsplit")
  return vim.api.nvim_get_current_win()
end

local function history(h)
  return table.concat(vim.api.nvim_buf_get_lines(h.bufs().history, 0, -1, false), "\n")
end

local function box_win(h)
  return vim.fn.bufwinid(h.bufs().input)
end

T.it("capabilities.chat_view is set; the version stays 0.1.0; bad options give a reason", function()
  with_chat(nil, function(ctx)
    T.eq(api.capabilities.chat_view, true)
    T.eq(api.version, "0.1.0")
    local win = vim.api.nvim_get_current_win()
    local h, why = api.open_chat({ backend = "nope", id = "s1", win = win })
    T.is_nil(h)
    T.contains(why, "no backend named nope")
    h, why = api.open_chat({ backend = "talk", id = "s1", win = 99999 })
    T.is_nil(h)
    T.contains(why, "win must be a valid window")
    h, why = api.open_chat({ backend = "talk", id = "missing", win = win })
    T.is_nil(h)
    T.contains(why, "has no chat missing")
    ctx.B.spec.store.get_chat = nil
    h, why = api.open_chat({ backend = "talk", id = "s1", win = win })
    T.is_nil(h)
    T.contains(why, "has no store.get_chat")
  end)
end)

T.it("open: the turns render in the caller's window, no range label, the view's window options", function()
  with_chat(nil, function()
    local win = vsplit()
    local h = api.open_chat({
      backend = "talk",
      id = "s1",
      win = win,
      title = "study chat",
      header = { "study mode · cautious" },
      agent_name = "luodda",
    })
    T.ok(h and h.valid(), "no handle")
    T.eq(h.win(), win)
    local text = history(h)
    T.contains(text, "study mode · cautious")
    T.contains(text, "what is a base case?")
    T.contains(text, "luodda")
    T.ok(not text:find("L1-L1", 1, true), "the range label is shown")
    T.ok(not text:find("agent ↩", 1, true), "agent_name not used")
    local wo = vim.wo[win]
    T.eq({ wo.wrap, wo.linebreak, wo.breakindent, wo.smoothscroll }, { true, true, true, false })
    T.contains(wo.fillchars, "lastline: ")
    T.contains(wo.statuscolumn, "'obelus.panel'.statuscol(")
    T.eq(wo.winbar, " study chat ")
    T.eq(vim.bo[h.bufs().history].filetype, "markdown")
    local bw = box_win(h)
    T.ok(bw ~= -1, "no reply box")
    T.eq(vim.wo[bw].statuscolumn, "")
    T.eq(vim.api.nvim_get_current_win(), bw) -- focus = "input" by default
    -- none of it is a review thread: not in the list, counts, batch, quickfix or JSONL
    local store = require("obelus.store")
    T.eq(#store.all(), 0)
    T.eq(#store.pending(), 0)
    T.ok(store.get("api:talk:chat:s1") ~= nil, "store.get does not find the chat")
    store.save()
    T.eq(vim.fn.readfile(store.store_path()), {})
    require("obelus.view").quickfix()
    T.eq(#vim.fn.getqflist(), 0)
  end)
end)

T.it("close, reopen and a new window: draft kept, on_close reasons, the window closes only on close()", function()
  with_chat(nil, function()
    local reasons = {}
    local function on_close(_, r)
      reasons[#reasons + 1] = r
    end
    local win = vsplit()
    local h = api.open_chat({ backend = "talk", id = "s1", win = win, on_close = on_close })
    -- typed into the box (not set_draft): close() itself must keep it
    vim.api.nvim_buf_set_lines(h.bufs().input, 0, -1, false, { "first line", "second line" })
    T.ok(vim.api.nvim_win_is_valid(win), "window closed early")
    h.close()
    T.eq(reasons, { "user" })
    T.ok(not vim.api.nvim_win_is_valid(win), "close() left the caller's window")
    T.eq(h.valid(), false)
    -- reopen: the draft is back in the box
    local win2 = vsplit()
    local h2 = api.open_chat({ backend = "talk", id = "s1", win = win2, on_close = on_close })
    T.eq(vim.api.nvim_buf_get_lines(h2.bufs().input, 0, -1, false), { "first line", "second line" })
    -- the same chat into another window: the view moves, the old window stays
    local win3 = vsplit()
    local h3 = api.open_chat({ backend = "talk", id = "s1", win = win3, on_close = on_close })
    T.ok(h3 == h2, "a new handle for the same chat")
    T.eq(h2.win(), win3)
    T.ok(vim.api.nvim_win_is_valid(win2), "moving closed the old window")
    T.eq(#reasons, 1)
    vim.api.nvim_win_close(win3, true)
    T.eq(reasons, { "user", "window" })
  end)
end)

T.it("replaced and backend reasons; unregister closes the view's window", function()
  with_chat(nil, function(ctx)
    ctx.B.chats["s2"] = { id = "s2", turns = {} }
    local reasons = {}
    local win = vsplit()
    api.open_chat({
      backend = "talk",
      id = "s1",
      win = win,
      on_close = function(_, r)
        reasons[#reasons + 1] = "s1:" .. r
      end,
    })
    local h2 = api.open_chat({
      backend = "talk",
      id = "s2",
      win = win,
      on_close = function(_, r)
        reasons[#reasons + 1] = "s2:" .. r
      end,
    })
    T.eq(reasons, { "s1:replaced" })
    T.ok(vim.api.nvim_win_is_valid(win), "replacing closed the window")
    T.ok(h2.valid(), "the new view is not live")
    api.unregister_backend("talk")
    T.eq(reasons, { "s1:replaced", "s2:backend" })
    T.ok(not vim.api.nvim_win_is_valid(win), "unregister left the window")
    T.is_nil(require("obelus.store").get("api:talk:chat:s2"))
  end)
end)

T.it("send goes to the backend with turn_id; events show; a reply finishing while closed shows on reopen", function()
  with_chat(nil, function(ctx)
    local win = vsplit()
    local h = api.open_chat({ backend = "talk", id = "s1", win = win })
    h.set_draft("and for fibonacci?")
    T.eq(h.send(), true)
    T.eq(#ctx.B.sends, 1)
    local req = ctx.B.sends[1].req
    T.eq({ req.id, req.text }, { "s1", "and for fibonacci?" })
    T.ok(type(req.turn_id) == "string" and req.turn_id ~= "", "no turn_id")
    T.eq(vim.api.nvim_buf_get_lines(h.bufs().input, 0, -1, false), { "" })
    local emit = ctx.B.sends[1].emit
    emit({ type = "start" })
    emit({ type = "tool", operation = "search" })
    require("obelus.chatview").refresh()
    T.contains(history(h), "searched the web")
    h.close()
    emit({ type = "delta", text = "Two base cases." })
    emit({ type = "done" })
    local h2 = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
    T.contains(history(h2), "Two base cases.")
    T.contains(history(h2), "and for fibonacci?")
  end)
end)

T.it("store reload: the view reads get_chat again, keeps window and draft, cancels the reply (invalidate)", function()
  with_chat(nil, function(ctx)
    local win = vsplit()
    local h = api.open_chat({ backend = "talk", id = "s1", win = win })
    h.send("a question")
    T.eq(#ctx.B.sends, 1)
    h.set_draft("still typing")
    ctx.B.chats["s1"].turns[#ctx.B.chats["s1"].turns + 1] = { author = "you", text = "from elsewhere", turn_id = "u9" }
    ctx.B.chats["s1"].turns[#ctx.B.chats["s1"].turns + 1] = { author = "agent", text = "answered elsewhere" }
    require("obelus.store").load()
    T.eq(ctx.B.reasons, { "invalidate" })
    T.ok(h.valid() and h.win() == win, "the view did not survive the reload")
    T.contains(history(h), "answered elsewhere")
    T.eq(vim.api.nvim_buf_get_lines(h.bufs().input, 0, -1, false), { "still typing" })
    T.is_nil(require("obelus.jobs").get("api:talk:chat:s1"))
  end)
end)

T.it("a closed chat refuses sends, keeps the draft, shows the reason, and its box is read-only", function()
  with_chat(nil, function(ctx)
    ctx.B.chats["s1"].closed = "the server stopped"
    local h = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
    T.contains(history(h), "the server stopped")
    T.eq(vim.bo[h.bufs().input].modifiable, false)
    local msgs, orig = {}, vim.notify
    vim.notify = function(m)
      msgs[#msgs + 1] = m
    end
    local ok = h.send("hello?")
    vim.notify = orig
    T.eq(ok, false)
    T.eq(#ctx.B.sends, 0)
    T.contains(msgs[1], "the server stopped")
    T.eq(require("obelus.store").pending_you_text(require("obelus.store").get("api:talk:chat:s1")), "hello?")
  end)
end)

T.it("caller keys and keys.chat are mapped on both buffers and go with them", function()
  with_chat({ keys = { chat = { close = "x" } } }, function()
    local hit = 0
    local h = api.open_chat({
      backend = "talk",
      id = "s1",
      win = vsplit(),
      keys = {
        {
          ",a",
          function()
            hit = hit + 1
          end,
          desc = "accept",
        },
      },
    })
    local bufs = h.bufs()
    for _, b in ipairs({ bufs.history, bufs.input }) do
      local found = false
      for _, m in ipairs(vim.api.nvim_buf_get_keymap(b, "n")) do
        found = found or m.lhs == ",a"
      end
      T.ok(found, "caller key missing on buffer " .. b)
    end
    vim.api.nvim_set_current_win(h.win())
    vim.api.nvim_feedkeys(",a", "x", false)
    T.eq(hit, 1)
    local maps = {}
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(bufs.history, "n")) do
      maps[m.lhs] = true
    end
    T.ok(maps["x"] and not maps["q"], "keys.chat.close not honoured")
    vim.api.nvim_feedkeys("x", "x", false)
    T.eq(h.valid(), false)
    T.ok(not vim.api.nvim_buf_is_valid(bufs.history) and not vim.api.nvim_buf_is_valid(bufs.input), "buffers stay")
  end)
end)

T.it("a markview on the runtimepath is never attached by a chat view; no corner spinner", function()
  local attached = 0
  package.loaded["markview.actions"] = {
    attach = function()
      attached = attached + 1
    end,
  }
  local ok, err = pcall(with_chat, { progress = { display = "corner" } }, function()
    local h = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
    h.send("go on")
    require("obelus.chatview").refresh()
    T.eq(attached, 0)
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      local b = vim.api.nvim_win_get_buf(w)
      local l = vim.api.nvim_buf_get_lines(b, 0, 1, false)[1] or ""
      T.ok(not l:find("obelus: 1 job", 1, true), "the corner spinner counts the chat")
    end
  end)
  package.loaded["markview.actions"] = nil
  if not ok then
    error(err, 0)
  end
end)

T.it("a failed turn puts its message back in the box; <CR> and send() retry it under the same turn_id", function()
  with_chat(nil, function(ctx)
    local h = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
    local input = h.bufs().input
    vim.api.nvim_buf_set_lines(input, 0, -1, false, { "why two base cases?" })
    vim.api.nvim_set_current_win(vim.fn.bufwinid(input))
    vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
    T.eq(#ctx.B.sends, 1)
    T.eq(vim.api.nvim_buf_get_lines(input, 0, -1, false), { "" })
    local id = ctx.B.sends[1].req.turn_id
    ctx.B.sends[1].emit({ type = "error", message = "provider overloaded" })
    T.eq(vim.api.nvim_buf_get_lines(input, 0, -1, false), { "why two base cases?" })
    -- <CR> retries the same message under the same turn_id
    vim.api.nvim_set_current_win(vim.fn.bufwinid(input))
    vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
    T.eq(#ctx.B.sends, 2)
    T.eq({ ctx.B.sends[2].req.turn_id, ctx.B.sends[2].req.text }, { id, "why two base cases?" })
    ctx.B.sends[2].emit({ type = "error" })
    T.eq(vim.api.nvim_buf_get_lines(input, 0, -1, false), { "why two base cases?" })
    -- h.send() with no text: the box's draft, the same turn_id again
    T.eq(h.send(), true)
    T.eq(ctx.B.sends[3].req.turn_id, id)
    ctx.B.sends[3].emit({ type = "delta", text = "Fibonacci needs both." })
    ctx.B.sends[3].emit({ type = "done" })
    T.eq(vim.api.nvim_buf_get_lines(input, 0, -1, false), { "" })
    T.contains(history(h), "Fibonacci needs both.")
    T.is_nil(require("obelus.store").pending_you_text(require("obelus.store").get("api:talk:chat:s1")))
  end)
end)

T.it("a long error row wraps in the view, never cut at the window's width", function()
  with_chat(nil, function(ctx)
    local win = vsplit()
    vim.api.nvim_win_set_width(win, 40)
    local h = api.open_chat({ backend = "talk", id = "s1", win = win })
    h.send("hello?")
    local msg = "you are signed out: run the sign-in command in a terminal, follow the link it prints, "
      .. "then come back and send again: https://example.invalid/sign-in/a-path-wider-than-the-window (TAIL-MARKER)"
    ctx.B.sends[1].emit({ type = "error", message = msg })
    local lines = vim.api.nvim_buf_get_lines(h.bufs().history, 0, -1, false)
    local joined = table.concat(vim.tbl_map(vim.trim, lines), " ")
    T.contains(joined, "error: " .. msg)
    for _, l in ipairs(lines) do -- only the one word wider than the window is left to the window's wrap
      T.ok(
        l:find("https://", 1, true) or vim.fn.strdisplaywidth(l) <= 40,
        "a history row is wider than the window: " .. l
      )
    end
  end)
end)

-- a send that fails, from the box; returns the handle and the reply-box buffer
local function failed_send(ctx, text)
  local h = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
  vim.api.nvim_buf_set_lines(h.bufs().input, 0, -1, false, { text })
  T.eq(h.send(), true)
  ctx.B.sends[#ctx.B.sends].emit({ type = "error", message = "provider overloaded" })
  return h
end

T.it("(b) a failed turn's message shows in the history as a draft, above what failed", function()
  with_chat(nil, function(ctx)
    local h = failed_send(ctx, "why two base cases?")
    local text = history(h)
    local you = text:find("you  · draft", 1, true)
    local msg = text:find("why two base cases?", 1, true)
    local err = text:find("error: provider overloaded", 1, true)
    T.ok(you and msg and err and you < msg and msg < err, "no draft turn above the error:\n" .. text)
  end)
end)

T.it("(c) closing the view never wipes a pending turn, with the box full or emptied", function()
  with_chat(nil, function(ctx)
    local store = require("obelus.store")
    local h = failed_send(ctx, "why two base cases?")
    h.close()
    T.eq(store.pending_you_text(store.get("api:talk:chat:s1")), "why two base cases?")
    local h2 = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
    T.eq(vim.api.nvim_buf_get_lines(h2.bufs().input, 0, -1, false), { "why two base cases?" })
    vim.api.nvim_buf_set_lines(h2.bufs().input, 0, -1, false, { "" }) -- the user empties the box
    h2.close()
    T.eq(store.pending_you_text(store.get("api:talk:chat:s1")), "why two base cases?")
    local h3 = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
    T.eq(vim.api.nvim_buf_get_lines(h3.bufs().input, 0, -1, false), { "why two base cases?" })
    T.eq(h3.send(), true)
    T.eq(ctx.B.sends[2].req.turn_id, ctx.B.sends[1].req.turn_id)
  end)
end)

T.it("(d) a chat that opens with a stored unanswered turn offers it; <CR> and send() ask under its turn_id", function()
  with_chat(nil, function(ctx)
    ctx.B.chats["s1"].turns[#ctx.B.chats["s1"].turns + 1] = { author = "you", text = "stored question", turn_id = "u7" }
    local store = require("obelus.store")
    local h = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
    local input = h.bufs().input
    T.eq(vim.api.nvim_buf_get_lines(input, 0, -1, false), { "stored question" })
    -- closing with it in the box adds no draft (it is the stored turn, not a new message)
    h.close()
    local n = #store.get("api:talk:chat:s1").turns
    h = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
    input = h.bufs().input
    T.eq(#store.get("api:talk:chat:s1").turns, n)
    vim.api.nvim_set_current_win(vim.fn.bufwinid(input))
    vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
    T.eq(#ctx.B.sends, 1)
    T.eq({ ctx.B.sends[1].req.turn_id, ctx.B.sends[1].req.text }, { "u7", "stored question" })
    ctx.B.sends[1].emit({ type = "error" })
    T.eq(h.send(), true) -- no text: the stored turn again
    T.eq({ ctx.B.sends[2].req.turn_id, ctx.B.sends[2].req.text }, { "u7", "stored question" })
    ctx.B.sends[2].emit({ type = "delta", text = "Answered at last." })
    ctx.B.sends[2].emit({ type = "done" })
    T.contains(history(h), "Answered at last.")
    T.eq(#vim.tbl_filter(function(t)
      return t.text == "stored question"
    end, store.get("api:talk:chat:s1").turns), 1)
  end)
end)

T.it("the statusline leaves out a chat view's job; :ObelusHints off clears the reply box footer", function()
  with_chat({ render = { hints = true } }, function()
    local h = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
    local iwin = vim.fn.bufwinid(h.bufs().input)
    T.ok(vim.api.nvim_win_get_config(iwin).footer ~= nil, "no footer with hints on")
    h.send("go on")
    T.eq(require("obelus.progress").statusline(), "")
    require("obelus").toggle_hints()
    local f = vim.api.nvim_win_get_config(iwin).footer
    T.ok(f == nil or f == "" or (type(f) == "table" and #f == 0), "the footer stays: " .. vim.inspect(f))
  end)
end)

T.it("emptying the box and closing drops an UNSENT draft; it does not come back on reopen", function()
  with_chat(nil, function()
    local store = require("obelus.store")
    local h = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
    vim.api.nvim_buf_set_lines(h.bufs().input, 0, -1, false, { "unsent typed draft xyz" })
    h.close()
    local h2 = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
    T.eq(vim.api.nvim_buf_get_lines(h2.bufs().input, 0, -1, false), { "unsent typed draft xyz" })
    vim.api.nvim_buf_set_lines(h2.bufs().input, 0, -1, false, { "" }) -- the user deletes it
    h2.close()
    T.is_nil(store.pending_you_text(store.get("api:talk:chat:s1")))
    local h3 = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
    T.eq(vim.api.nvim_buf_get_lines(h3.bufs().input, 0, -1, false), { "" })
    T.ok(not history(h3):find("unsent typed draft xyz", 1, true), "the deleted draft is in the history")
  end)
end)

T.it("emptying the box and closing keeps a stored unanswered turn; the next open offers it again", function()
  with_chat(nil, function(ctx)
    ctx.B.chats["s1"].turns[#ctx.B.chats["s1"].turns + 1] = { author = "you", text = "stored question", turn_id = "u7" }
    local h = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
    vim.api.nvim_buf_set_lines(h.bufs().input, 0, -1, false, { "" })
    h.close()
    local h2 = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
    T.eq(vim.api.nvim_buf_get_lines(h2.bufs().input, 0, -1, false), { "stored question" })
    T.eq(h2.send(), true)
    T.eq(ctx.B.sends[1].req.turn_id, "u7")
  end)
end)

-- a draft typed while a reply is in flight, saved by closing the view
local function mid_flight_draft(ctx, text)
  local h = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
  h.send("first question")
  vim.api.nvim_buf_set_lines(h.bufs().input, 0, -1, false, { text })
  h.close()
  local h2 = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
  T.eq(vim.api.nvim_buf_get_lines(h2.bufs().input, 0, -1, false), { text })
  return h2, ctx.B.sends[1].emit
end

T.it("Q2g: a draft saved mid-reply, emptied and closed, is gone after the reply is done", function()
  with_chat(nil, function(ctx)
    local store = require("obelus.store")
    local h2, emit = mid_flight_draft(ctx, "mid-flight unsent draft")
    vim.api.nvim_buf_set_lines(h2.bufs().input, 0, -1, false, { "" })
    h2.close()
    T.is_nil(store.pending_you_text(store.get("api:talk:chat:s1")), "the emptied draft is still pending")
    emit({ type = "done", text = "first answer" })
    T.is_nil(store.pending_you_text(store.get("api:talk:chat:s1")))
    local h3 = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
    T.eq(vim.api.nvim_buf_get_lines(h3.bufs().input, 0, -1, false), { "" })
    T.contains(history(h3), "first answer")
  end)
end)

T.it('Q2g2: mid-reply, set_draft("") and <C-s> on an empty box drop the draft', function()
  with_chat(nil, function(ctx)
    local store = require("obelus.store")
    local h = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
    h.send("first question")
    h.set_draft("mid-flight via set_draft")
    T.eq(store.pending_you_text(store.get("api:talk:chat:s1")), "mid-flight via set_draft")
    h.set_draft("")
    T.is_nil(store.pending_you_text(store.get("api:talk:chat:s1")), 'set_draft("") kept it')
    h.set_draft("mid-flight again")
    vim.api.nvim_buf_set_lines(h.bufs().input, 0, -1, false, { "" })
    vim.api.nvim_set_current_win(vim.fn.bufwinid(h.bufs().input))
    vim.api.nvim_feedkeys(vim.keycode("<C-s>"), "x", false)
    T.is_nil(store.pending_you_text(store.get("api:talk:chat:s1")), "<C-s> on an empty box kept it")
    ctx.B.sends[1].emit({ type = "done", text = "first answer" })
    T.is_nil(store.pending_you_text(store.get("api:talk:chat:s1")))
  end)
end)

T.it("Q2h: a draft saved mid-reply and emptied does not eclipse the turn that then fails", function()
  with_chat(nil, function(ctx)
    local store = require("obelus.store")
    local h2, emit = mid_flight_draft(ctx, "mid-flight unsent draft")
    vim.api.nvim_buf_set_lines(h2.bufs().input, 0, -1, false, { "" })
    h2.close()
    emit({ type = "error", message = "boom" })
    T.eq(store.pending_you_text(store.get("api:talk:chat:s1")), "first question")
    local h3 = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
    T.eq(vim.api.nvim_buf_get_lines(h3.bufs().input, 0, -1, false), { "first question" })
    T.contains(history(h3), "error: boom")
    T.eq(h3.send(), true)
    T.eq(ctx.B.sends[2].req.turn_id, ctx.B.sends[1].req.turn_id)
  end)
end)

-- A cursor plugin (smear-cursor.nvim) re-reads the cursor on every vim.on_key
-- and window event. A repaint while a reply streams (each progress tick) must
-- give it none, with the cursor in the box (it is not the history's filetype).
T.it("a streaming reply repaints with no keys and no window change; the history still follows the bottom", function()
  with_chat(nil, function(ctx)
    local h = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
    local box = box_win(h)
    T.eq(vim.api.nvim_get_current_win(), box)
    h.set_draft("and for fibonacci?")
    T.eq(h.send(), true)
    local emit = ctx.B.sends[1].emit
    emit({ type = "start" })
    local seen = {}
    local ns = vim.api.nvim_create_namespace("chatview_spec_on_key")
    vim.on_key(function(k)
      seen[#seen + 1] = vim.fn.keytrans(k)
    end, ns)
    local g = vim.api.nvim_create_augroup("chatview_spec_probe", { clear = true })
    vim.api.nvim_create_autocmd({ "WinEnter", "WinLeave", "BufEnter", "BufLeave" }, {
      group = g,
      callback = function(a)
        seen[#seen + 1] = a.event
      end,
    })
    local cursor = vim.api.nvim_win_get_cursor(box)
    local ok, err = pcall(function()
      for i = 1, 40 do
        emit({ type = "delta", text = "word" .. i .. " " })
        require("obelus.chatview").refresh() -- the progress tick
      end
    end)
    vim.on_key(nil, ns)
    vim.api.nvim_del_augroup_by_id(g)
    if not ok then
      error(err, 0)
    end
    T.eq(seen, {}, "keys or window events during the repaints")
    T.eq(vim.api.nvim_get_current_win(), box)
    T.eq(vim.api.nvim_win_get_cursor(box), cursor)
    local hist = h.win()
    T.eq(vim.fn.getwininfo(hist)[1].botline, vim.api.nvim_buf_line_count(h.bufs().history), "not seated")
    emit({ type = "done" })
    T.contains(history(h), "word40")
  end)
end)

T.it("a repaint leaves an unchanged reply box in place (getwininfo stays right until the next redraw)", function()
  with_chat(nil, function(ctx)
    vim.cmd("rightbelow vsplit") -- not at column 1: a re-placed box then reads one window offset too far right
    local h = api.open_chat({ backend = "talk", id = "s1", win = vim.api.nvim_get_current_win() })
    local box = box_win(h)
    h.set_draft("and for fibonacci?")
    h.send()
    ctx.B.sends[1].emit({ type = "start" })
    require("obelus.chatview").refresh()
    vim.cmd("redraw")
    local pos = { vim.fn.getwininfo(box)[1].winrow, vim.fn.getwininfo(box)[1].wincol }
    for _ = 1, 3 do
      require("obelus.chatview").refresh()
    end
    T.eq({ vim.fn.getwininfo(box)[1].winrow, vim.fn.getwininfo(box)[1].wincol }, pos)
    ctx.B.sends[1].emit({ type = "delta", text = "Two base cases." })
    ctx.B.sends[1].emit({ type = "done" })
  end)
end)

-- Neovim sends every wincmd direction from a float to the previous window and
-- never moves into one; the view routes both, for any typed key that runs wincmd.
local function typed_move(d)
  vim.api.nvim_feedkeys(vim.keycode("<C-w>" .. d), "xt", false)
  vim.wait(20) -- the redirect into the box runs after the key's command
end

T.it("window moves: wincmd from the box leaves the view, wincmd into the view lands in the box", function()
  with_chat(nil, function()
    local cur = vim.api.nvim_get_current_win
    local function key(k)
      vim.api.nvim_feedkeys(vim.keycode(k), "x", false)
    end
    local plan = cur()
    vim.cmd("rightbelow vsplit")
    local win = cur()
    local h = api.open_chat({ backend = "talk", id = "s1", win = win })
    local box = box_win(h)
    T.eq(cur(), box, "open")
    typed_move("h")
    T.eq(cur(), plan, "box, wincmd h")
    typed_move("l")
    T.eq(cur(), box, "plan, wincmd l")
    key("<Tab>")
    T.eq(cur(), win, "box, Tab")
    typed_move("h")
    T.eq(cur(), plan, "history, wincmd h")
    typed_move("l")
    T.eq(cur(), box, "plan, wincmd l (left from the history)")
    key("<S-Tab>")
    T.eq(cur(), win, "box, S-Tab")
    key("<S-Tab>")
    T.eq(cur(), box, "history, S-Tab")
    key("<Tab>")
    key("<Tab>")
    T.eq(cur(), box, "history, Tab")
    typed_move("h")
    T.eq(cur(), plan, "box entered by Tab, wincmd h")
    h.focus("history")
    T.eq(cur(), win, "focus('history') from outside stays in the history")
    -- a window below the view: the same by j and k
    vim.cmd("belowright split")
    local below = cur()
    vim.api.nvim_win_set_buf(below, vim.api.nvim_create_buf(false, true))
    vim.wait(20)
    typed_move("k")
    T.eq(cur(), box, "below, wincmd k")
    typed_move("j")
    T.eq(cur(), below, "box, wincmd j")
  end)
end)

-- A plugin that makes the history window current means that window: only a
-- typed move is sent on to the box (Reviewer 9: :terminal opened in the box).
T.it("a plugin setting the history window keeps it: its wincmd, its split and its :terminal", function()
  with_chat(nil, function()
    local cur = vim.api.nvim_get_current_win
    local plan = cur()
    vim.cmd("rightbelow vsplit")
    local win = cur()
    local h = api.open_chat({ backend = "talk", id = "s1", win = win })
    local box = box_win(h)
    local got = {}
    local function try(name, fn)
      vim.api.nvim_set_current_win(plan)
      vim.wait(20)
      local ok, err = pcall(fn)
      vim.wait(20)
      got[name] = ok and cur() or ("error: " .. tostring(err))
    end
    try("wincmd l", function()
      vim.cmd("wincmd l")
    end)
    local split
    try("split", function()
      vim.api.nvim_set_current_win(win)
      vim.cmd("split")
      split = cur()
    end)
    -- the split is a new split window of the history (its buffer), not of the box
    got.split = split
        and {
          float = vim.api.nvim_win_get_config(split).relative ~= "",
          history = vim.api.nvim_win_get_buf(split) == h.bufs().history,
        }
      or got.split
    local want = { ["wincmd l"] = win, split = { float = false, history = true }, terminal = win }
    if split and split ~= box and split ~= win and vim.api.nvim_win_is_valid(split) then
      vim.api.nvim_win_close(split, true)
    end
    try("terminal", function()
      vim.api.nvim_set_current_win(win)
      vim.cmd("terminal true")
    end)
    local tbuf = vim.api.nvim_win_get_buf(got.terminal == win and win or cur())
    T.eq(got, want, "where each plugin action ended up (history " .. win .. ", box " .. box .. ")")
    T.eq(vim.bo[vim.api.nvim_win_get_buf(win)].buftype, "terminal", "the terminal is not in the history window")
    T.ok(not h.valid(), "the view did not close when its window took the terminal")
    pcall(vim.cmd, "bwipe! " .. tbuf)
  end)
end)

-- Luodda's zen (a float of its own over a float chat view): it lowers the
-- chat floats under it, closes, raises them again and focuses the history
-- again, all from Lua (its smoke test, pair run with c3b84c7).
T.it("a float view under a plugin's float: the plugin's focus and zindex changes stand", function()
  with_chat(nil, function()
    local cur = vim.api.nvim_get_current_win
    local code = cur() -- the split the plugin's float covers
    local fw = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true, {
      relative = "editor",
      row = 2,
      col = 10,
      width = 50,
      height = 18,
      zindex = 50,
    })
    local h = api.open_chat({ backend = "talk", id = "s1", win = fw, focus = "history" })
    local box = box_win(h)
    T.eq(cur(), fw)
    local z0 = vim.api.nvim_win_get_config(box).zindex
    local zen = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true, {
      relative = "editor",
      row = 1,
      col = 2,
      width = 40,
      height = 8,
      zindex = 40,
    })
    vim.api.nvim_win_set_config(box, { zindex = 1 }) -- under the plugin's float
    require("obelus.chatview").refresh() -- a progress tick meanwhile
    T.eq(vim.api.nvim_win_get_config(box).zindex, 1, "a repaint put the box back over the plugin's float")
    vim.api.nvim_win_close(zen, true)
    vim.api.nvim_set_current_win(code) -- where its float was opened from
    vim.wait(20)
    vim.api.nvim_win_set_config(box, { zindex = z0 })
    vim.api.nvim_set_current_win(fw) -- back to the window it came from
    vim.wait(20)
    require("obelus.chatview").refresh()
    T.eq({ cur(), vim.api.nvim_win_get_config(box).zindex }, { fw, z0 }, "history " .. fw .. ", box " .. box)
  end)
end)

local function long_chat(ctx, n)
  local turns = {}
  for i = 1, n do
    turns[#turns + 1] = { author = "you", text = "invented question " .. i, turn_id = "q" .. i }
    turns[#turns + 1] = { author = "agent", text = "invented answer " .. i .. " with a few more words in it" }
  end
  ctx.B.chats["s1"].turns = turns
end

local function topline(win)
  return vim.api.nvim_win_call(win, vim.fn.winsaveview).topline
end

local function key(k, flags)
  vim.api.nvim_feedkeys(vim.keycode(k), flags or "x", false)
end

-- (C) keys.band_scroll (<A-u>/<A-d>) in the reply box, as in the review panel's box
T.it("(C) band_scroll in the reply box scrolls the history half a page; the box keeps its cursor", function()
  with_chat(nil, function(ctx)
    long_chat(ctx, 30)
    local h = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
    local box, hist = box_win(h), h.win()
    vim.api.nvim_buf_set_lines(h.bufs().input, 0, -1, false, { "half typed" })
    vim.api.nvim_win_set_cursor(box, { 1, 4 })
    local seated = topline(hist)
    T.ok(seated > 1, "the history is not taller than the window")
    local half = math.floor(vim.fn.getwininfo(hist)[1].height / 2)
    key("<A-u>")
    local up = topline(hist)
    T.ok(up < seated and up >= seated - half, "normal <A-u>: " .. seated .. " -> " .. up)
    T.eq(vim.api.nvim_get_current_win(), box)
    T.eq(vim.api.nvim_win_get_cursor(box), { 1, 4 })
    local in_insert
    vim.keymap.set("i", "<F9>", function()
      in_insert = { vim.api.nvim_get_mode().mode, vim.api.nvim_get_current_win(), topline(hist) }
    end, { buffer = h.bufs().input })
    key("a<A-u><F9><Esc>") -- insert mode: scrolled, still inserting in the box, no text typed
    T.eq(in_insert, { "i", box, in_insert[3] })
    T.ok(in_insert[3] < up, "insert <A-u> did not scroll")
    T.eq(vim.api.nvim_buf_get_lines(h.bufs().input, 0, -1, false), { "half typed" })
    key("a<A-d><A-d><A-d><A-d><Esc>")
    T.eq(topline(hist), seated, "<A-d> back down stops at the seated bottom")
    T.eq(vim.api.nvim_get_current_win(), box)
  end)
end)

-- (D) keys.chat.pin (<M-b>): back to the bottom, kept there while a reply streams
T.it("(D) pin from the box and the history: to the bottom, kept there through the next delta", function()
  with_chat(nil, function(ctx)
    long_chat(ctx, 30)
    local h = api.open_chat({ backend = "talk", id = "s1", win = vsplit() })
    local box, hist = box_win(h), h.win()
    local hbuf = h.bufs().history
    local function at_bottom()
      return vim.fn.getwininfo(hist)[1].botline >= vim.api.nvim_buf_line_count(hbuf)
    end
    h.set_draft("and for fibonacci?")
    h.send()
    local emit = ctx.B.sends[1].emit
    emit({ type = "start" })
    key("<A-u><A-u>")
    local up = topline(hist)
    emit({ type = "delta", text = ("streamed words "):rep(30) })
    require("obelus.chatview").refresh()
    T.eq(topline(hist), up, "scrolled up, a delta moved the view")
    key("<M-b>")
    T.eq(vim.api.nvim_get_current_win(), box)
    T.ok(at_bottom(), "pin from the box: not at the bottom")
    emit({ type = "delta", text = ("more streamed words "):rep(30) })
    require("obelus.chatview").refresh()
    T.ok(at_bottom(), "the pin did not survive the next delta")
    -- from the history
    key("<A-u><A-u>")
    key("<Tab>")
    T.eq(vim.api.nvim_get_current_win(), hist)
    key("<M-b>")
    T.eq(vim.api.nvim_get_current_win(), hist)
    T.ok(at_bottom(), "pin from the history: not at the bottom")
    emit({ type = "delta", text = ("last streamed words "):rep(30) })
    require("obelus.chatview").refresh()
    T.ok(at_bottom(), "the pin from the history did not survive the next delta")
    emit({ type = "done" })
  end)
end)

-- the look (opts.look) and the reply box's rows (opts.box_rows) ---------------

-- the fill groups of a chat view, and the ones that keep their colour
local FILLS = { "ObelusThreadText", "ObelusReplyText", "ObelusReplyBg", "ObelusReplyCode", "ObelusInput" }
local KEEPS = { "ObelusThreadBar", "ObelusReplyBar", "ObelusReplyRule", "ObelusInputBorder" }

-- `ns`'s colour of `name`, which the view's namespaces all define (an empty
-- group in a namespace draws as one with no colour)
local function drawn(ns, name)
  return vim.api.nvim_get_hl(ns, { name = name, link = false })
end

T.it("look and box_rows: the capabilities are set, and a bad value gives a reason", function()
  with_chat(nil, function()
    T.eq({ api.capabilities.chat_look, api.capabilities.chat_box_rows }, { true, true })
    local win = vsplit()
    for _, case in ipairs({
      { { look = "glass" }, 'look must be "bubbles" or "plain"' },
      { { look = true }, 'look must be "bubbles" or "plain"' },
      { { box_rows = 3 }, "box_rows must be a table" },
      { { box_rows = { min = 0 } }, "box_rows.min must be a whole number from 1 to 1000" },
      { { box_rows = { max = 2.5 } }, "box_rows.max must be a whole number from 1 to 1000" },
      { { box_rows = { history = -1 } }, "box_rows.history must be a whole number from 0 to 1000" },
      { { box_rows = { history = "10" } }, "box_rows.history must be a whole number" },
      { { box_rows = { min = 4, max = 2 } }, "box_rows.max (2) is under box_rows.min (4)" },
      { { box_rows = { max = 2 } }, "box_rows.max (2) is under box_rows.min (3)" },
    }) do
      local h, why = api.open_chat(vim.tbl_extend("force", { backend = "talk", id = "s1", win = win }, case[1]))
      T.is_nil(h, vim.inspect(case[1]))
      T.contains(why, case[2])
    end
    T.ok(api.open_chat({ backend = "talk", id = "s1", win = win, look = "plain", box_rows = { min = 1 } }))
  end)
end)

-- fn(ctx, plain, bubbles): a plain view of chat s1 and a bubbles view of chat s2,
-- side by side, over a theme with a Normal bg
local function two_looks(fn)
  with_chat(nil, function(ctx)
    vim.api.nvim_set_hl(0, "Normal", { fg = 0xcdd6f4, bg = 0x1e1e2e })
    require("obelus.thread").setup_highlights()
    ctx.B.chats.s2 = vim.tbl_extend("force", vim.deepcopy(ctx.B.chats.s1), { id = "s2" })
    local ok, err = pcall(function()
      local before = {}
      for _, g in ipairs(vim.list_extend(vim.list_slice(FILLS), KEEPS)) do
        before[g] = vim.api.nvim_get_hl(0, { name = g })
      end
      local plain = api.open_chat({ backend = "talk", id = "s1", win = vsplit(), look = "plain", focus = false })
      local bubbles = api.open_chat({ backend = "talk", id = "s2", win = vsplit(), focus = false })
      T.ok(plain and bubbles, "both views open")
      fn(ctx, plain, bubbles, before)
    end)
    vim.api.nvim_set_hl(0, "Normal", {})
    if not ok then
      error(err, 0)
    end
  end)
end

-- what a view's windows draw `name` with: { history, box } (a window
-- namespace of the plain look, else the global groups)
local function view_hl(h, name)
  local thread = require("obelus.thread")
  local function of(w)
    local ns = vim.api.nvim_get_hl_ns({ winid = w })
    return drawn((ns == thread.PLAIN_NS or ns == thread.PLAIN_BOX_NS) and ns or 0, name)
  end
  return { of(h.win()), of(box_win(h)) }
end

T.it(
  "look: a plain view draws with no fill and keeps the bars' colours; Obelus's groups and a bubbles view keep theirs",
  function()
    two_looks(function(_, plain, bubbles, before)
      for _, g in ipairs(FILLS) do
        local p, b = view_hl(plain, g), view_hl(bubbles, g)
        T.is_nil(p[1].bg, g .. ": the plain history has a fill")
        T.is_nil(p[2].bg, g .. ": the plain box has a fill")
        T.ok(b[1].bg ~= nil and b[2].bg ~= nil, g .. ": the bubbles view lost its fill")
        T.eq(p[1].fg, b[1].fg, g .. ": the text colour differs")
      end
      for _, g in ipairs(KEEPS) do
        T.ok(view_hl(plain, g)[1].fg ~= nil, g .. ": no colour in the plain view")
        T.eq(view_hl(plain, g)[1].fg, view_hl(bubbles, g)[1].fg, g .. ": the colour differs")
      end
      -- the box's own window groups: its text and border, with no fill
      local box = box_win(plain)
      local ns = vim.api.nvim_get_hl_ns({ winid = box })
      T.is_nil(drawn(ns, "ObelusInput").bg)
      T.eq(vim.api.nvim_get_hl(ns, { name = "FloatBorder" }).link, "ObelusInputBorder")
      T.eq(drawn(ns, "ObelusInputBorder").fg, drawn(0, "ObelusInputBorder").fg, "the border keeps its colour")
      T.is_nil(drawn(ns, "ObelusInputBorder").bg, "the border has a fill")
      for g, hl in pairs(before) do
        T.eq(vim.api.nvim_get_hl(0, { name = g }), hl, g .. " changed")
      end
      -- the colours follow the theme
      vim.api.nvim_set_hl(0, "DiagnosticOk", { fg = 0x00ff00 })
      vim.cmd("doautocmd ColorScheme")
      T.eq(view_hl(plain, "ObelusReplyBar")[1].fg, 0x00ff00, "the plain look did not follow the theme")
      T.is_nil(view_hl(plain, "ObelusReplyText")[1].bg)
    end)
  end
)

T.it(
  "look: a view moved to another window takes its look along; a window it leaves gets its own 'winhighlight' back",
  function()
    two_looks(function(_, plain)
      local old = vsplit()
      vim.wo[old].winhighlight = "Normal:ErrorMsg" -- the caller's own, before the view
      T.ok(api.open_chat({ backend = "talk", id = "s1", win = old, focus = false }), "moved into it")
      T.eq(vim.api.nvim_get_hl_ns({ winid = old }), require("obelus.thread").PLAIN_NS)
      local new = vsplit()
      vim.wo[new].winhighlight = "Normal:ErrorMsg"
      T.ok(api.open_chat({ backend = "talk", id = "s1", win = new, focus = false }), "reopen")
      T.eq(plain.win(), new)
      T.eq(vim.api.nvim_get_hl_ns({ winid = new }), require("obelus.thread").PLAIN_NS, "the look stays plain")
      T.ok(
        vim.api.nvim_get_hl_ns({ winid = old }) ~= require("obelus.thread").PLAIN_NS,
        "the old window kept the plain look"
      )
      local ns = vim.api.nvim_get_hl_ns({ winid = old })
      T.eq(vim.api.nvim_get_hl(ns, { name = "Normal" }).link, "ErrorMsg", "its winhighlight is not used")
      -- an explicit look on a reopen wins over the view's own
      T.ok(api.open_chat({ backend = "talk", id = "s1", win = new, look = "bubbles", focus = false }))
      local function winhl_used(w)
        return vim.api.nvim_get_hl(vim.api.nvim_get_hl_ns({ winid = w }), { name = "Normal" }).link == "ErrorMsg"
      end
      T.ok(winhl_used(new), "bubbles: the window's winhighlight is not used")
      T.ok(view_hl(plain, "ObelusReplyText")[1].bg ~= nil)
      -- a view replaced in its window leaves no plain look behind
      T.ok(api.open_chat({ backend = "talk", id = "s1", win = new, look = "plain", focus = false }))
      T.ok(api.open_chat({ backend = "talk", id = "s2", win = new, focus = false }), "another chat takes the window")
      T.ok(winhl_used(new), "the plain look stayed on the replaced view's window")
      -- a view whose window shows another buffer ends; the window keeps nothing of it
      T.ok(api.open_chat({ backend = "talk", id = "s2", win = new, look = "plain", focus = false }))
      T.eq(vim.api.nvim_get_hl_ns({ winid = new }), require("obelus.thread").PLAIN_NS)
      vim.api.nvim_win_set_buf(new, vim.api.nvim_create_buf(true, false))
      T.ok(winhl_used(new), "the plain look stayed after the view's buffer left the window")
    end)
  end
)

-- the box's rows after `lines` in it
local function rows_with(h, lines)
  local buf = h.bufs().input
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
  return vim.api.nvim_win_get_height(box_win(h))
end

local function n_lines(n)
  local out = {}
  for i = 1, n do
    out[i] = "line " .. i
  end
  return out
end

T.it("box_rows: an empty box of one row grows with its text up to max; Obelus's default stays 3 to 10", function()
  with_chat(nil, function(ctx)
    ctx.B.chats.s2 = vim.tbl_extend("force", vim.deepcopy(ctx.B.chats.s1), { id = "s2" })
    vim.cmd("vsplit")
    vim.cmd("resize 40")
    local h = api.open_chat({
      backend = "talk",
      id = "s1",
      win = vim.api.nvim_get_current_win(),
      box_rows = { min = 1, max = 10, history = 10 },
    })
    T.eq(rows_with(h, { "" }), 1, "empty")
    T.eq(rows_with(h, n_lines(2)), 2)
    T.eq(rows_with(h, n_lines(7)), 7)
    T.eq(rows_with(h, n_lines(10)), 10)
    T.eq(rows_with(h, n_lines(14)), 10, "the cap")
    T.eq(rows_with(h, { "" }), 1, "emptied")
    -- the history's blank rows under the box follow it: one box row and its border
    local hb = h.bufs().history
    local last = vim.api.nvim_buf_get_lines(hb, -4, -1, false)
    T.eq(last, { "", "", "" })
    vim.cmd("wincmd w")
    local d = api.open_chat({ backend = "talk", id = "s2", win = vsplit() })
    T.eq(rows_with(d, { "" }), 3, "the default view")
    T.eq(rows_with(d, n_lines(12)), 10, "the default cap")
  end)
end)

T.it(
  "box_rows: the box stops growing at the history's minimum and scrolls inside; a taller window lets it grow",
  function()
    with_chat(nil, function()
      vim.cmd("vsplit")
      local win = vim.api.nvim_get_current_win()
      vim.cmd("resize 17") -- 16 text rows under the winbar
      local h = api.open_chat({
        backend = "talk",
        id = "s1",
        win = win,
        title = "chat",
        box_rows = { min = 1, max = 10, history = 10 },
      })
      T.eq(vim.fn.getwininfo(win)[1].height, 16)
      T.eq(rows_with(h, n_lines(3)), 3)
      T.eq(rows_with(h, n_lines(8)), 4, "16 rows - 10 of history - 2 of border")
      local box = box_win(h)
      vim.api.nvim_set_current_win(box)
      vim.api.nvim_win_set_cursor(box, { 8, 0 })
      vim.cmd("redraw")
      T.eq(vim.fn.line("w$", box), 8, "the last line shows: the box scrolls inside itself")
      vim.api.nvim_win_set_height(win, 23)
      vim.cmd("doautocmd WinResized")
      T.eq(vim.api.nvim_win_get_height(box_win(h)), 8, "grown with the window")
      vim.api.nvim_win_set_height(win, 13)
      vim.cmd("doautocmd WinResized")
      T.eq(vim.api.nvim_win_get_height(box_win(h)), 1, "a window too short keeps min")
    end)
  end
)
