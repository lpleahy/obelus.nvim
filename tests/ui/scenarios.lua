-- UI snapshot scenarios. Each runs in a FRESH child nvim (tests/ui/run.lua), at
-- every size, from the same synthetic fixture: no agents, no network, no user
-- config. The fake transport (tests/fake.lua) drives streaming exactly like
-- transport/cli.lua does, synchronously.
--
-- A scenario only arranges state; capture happens afterwards in child.lua. Keep
-- every scenario deterministic: no wall-clock waits. Timers and vim.schedule run
-- on the child's VIRTUAL clock (child.lua): C.settle() runs everything runnable
-- now, to quiescence; C.advance(ms) moves the clock. Host load cannot change it.
local C = _G.__ui

local S = { list = {} }

local function scenario(name, fn, opts)
  opts = opts or {}
  S.list[#S.list + 1] = { name = name, fn = fn, kind = opts.kind, sizes = opts.sizes, hidden = opts.hidden }
end

-- the source file every scenario annotates (plain buffer: no filetype/syntax, so
-- the screen shows obelus's decorations, not a syntax theme)
local SOURCE = {
  "-- sample.lua: a small module the fixtures annotate",
  "local M = {}",
  "",
  "local function clamp(x, lo, hi)",
  "  if x < lo then",
  "    return lo",
  "  end",
  "  return math.min(x, hi)",
  "end",
  "",
  "function M.scale(values, factor)",
  "  local out = {}",
  "  for i, v in ipairs(values) do",
  "    out[i] = clamp(v * factor, 0, 100)",
  "  end",
  "  return out",
  "end",
  "",
  "function M.sum(values)",
  "  local total = 0",
  "  for _, v in ipairs(values) do",
  "    total = total + v",
  "  end",
  "  return total",
  "end",
  "",
  "return M",
}

local LONG_AGENT = table.concat({
  "Good catch. `clamp` is applied **after** the multiply, so a negative `factor` silently",
  "maps every value to `0` instead of raising. Two options:",
  "",
  "1. Validate `factor` up front and `error()` on a negative value.",
  "2. Clamp the *input* first, then scale — this keeps the contract but changes rounding.",
  "",
  "```lua",
  "function M.scale(values, factor)",
  '  assert(factor >= 0, "factor must be non-negative")',
  "  local out = {}",
  "  for i, v in ipairs(values) do",
  "    out[i] = clamp(v * factor, 0, 100)",
  "  end",
  "  return out",
  "end",
  "```",
  "",
  "| option | breaks callers | cost |",
  "| --- | --- | --- |",
  "| validate | yes, on bad input | O(1) |",
  "| clamp first | no | O(n) |",
  "",
  "> I'd go with option 1: it fails loudly, which matches `M.sum`'s behaviour.",
}, "\n")

-- Fresh obelus over the fixed project root (the child's cwd), builtin renderer,
-- fake transport installed, and every wall-clock knob pinned:
--   panel fill throttle / preview settle -> 0 (run on the next loop turn)
--   progress tick -> effectively never repeats: the timer's FIRST tick fires
--   immediately (frame 1 -> 2) and the next would be ~11 days later, so every
--   spinner glyph on screen is frame 2 ("⠙") — frozen, not sampled.
local function fresh(opts)
  local H = require("helpers")
  _G.T = H
  local root = vim.fn.getcwd()
  local base = {
    root = root,
    render = { renderer = "builtin" },
    transport = { dispatch = "fake" },
  }
  local ctx = H.fresh(vim.tbl_deep_extend("force", base, opts or {}))
  local F = require("fake")
  F.reset()
  F.install()
  require("obelus.panel")._timing.fill_throttle = 0
  require("obelus.panel")._timing.preview_settle = 0
  require("obelus.progress")._timing.tick = 1e9
  ctx.F = F
  vim.fn.writefile(SOURCE, root .. "/sample.lua")
  vim.cmd("edit sample.lua")
  ctx.buf = vim.api.nvim_get_current_buf()
  ctx.file = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ":p")
  -- the registry as setup() + opening the file left it; captures diff against it
  -- to pin first-use registrations (see child.lua's capture)
  C.settle()
  C.post_setup = C.registry_state()
  return ctx
end

local function add(ctx, over)
  local sl, el = over.sl or 11, over.el or over.sl or 11
  over.sl, over.el = nil, nil
  local sel = {}
  for l = sl, el do
    sel[#sel + 1] = SOURCE[l]
  end
  return ctx.store.add(vim.tbl_deep_extend("force", {
    file = ctx.file,
    range = { sl = sl, el = el },
    kind = "line",
    selected_text = sel,
    comment = "negative factors are clamped to 0 silently — intended?",
  }, over))
end

local function cursor(row, col)
  vim.api.nvim_win_set_cursor(0, { row, col or 0 })
  require("obelus.render").on_cursor()
end

-- the chat's docked reply box is revealed by deferred work: settle, then REQUIRE
-- it (a chat that never finished opening must fail the scenario, not be captured)
local function wait_chat(panel)
  C.settle()
  local g = panel.geom()
  assert(g ~= nil and g.input_win ~= nil and not g.input_pending_reveal, "chat did not finish opening")
end

-- ── inline annotations (bands disabled: signs + line tint + eol preview) ──────
scenario("annotations_linewise_charwise", function()
  local ctx = fresh({ render = { bands = { enabled = false } } })
  add(ctx, { sl = 11, el = 13 })
  add(ctx, {
    sl = 20,
    el = 20,
    kind = "char",
    range = { sl = 20, el = 20, sc = 9, ec = 13 },
    selected_text = { "total" },
    comment = "name this `sum`?\nsecond line of the note",
  })
  add(ctx, { sl = 4, ask = true, comment = "why not math.max(lo, math.min(x, hi))?" })
  require("obelus.render").render_all()
  cursor(1)
  C.settle()
end)

-- a settled conversation: you -> agent -> you -> agent (markdown-heavy last turn)
local function conversation(ctx, over)
  local c = add(ctx, over or {})
  ctx.store.add_turn(c.id, "agent", "It is intended for inputs, but `factor` itself is never checked.")
  ctx.store.add_turn(c.id, "you", "so what happens with factor = -2? see @sample.lua")
  ctx.store.add_turn(c.id, "agent", LONG_AGENT)
  return c
end

-- a short settled thread: one exchange
local function short_thread(ctx, over)
  local c = add(ctx, over or {})
  ctx.store.add_turn(c.id, "agent", "Yes — **intended**. Inputs are percentages; see `clamp`.")
  return c
end

-- ── resolved / hidden states ──────────────────────────────────────────────────
scenario("resolved_hidden", function()
  local ctx = fresh({ render = { bands = { style = "inline" } } })
  local c = short_thread(ctx, { sl = 11 })
  ctx.store.resolve(c.id)
  add(ctx, { sl = 19, comment = "open thread next to a resolved one" })
  require("obelus.render").render_all()
  cursor(11) -- on the resolved comment: hidden => no band, only the ✓ sign
  C.settle()
end)

scenario("resolved_shown_band", function()
  local ctx = fresh({ render = { bands = { style = "inline" } } })
  local c = short_thread(ctx, { sl = 11 })
  ctx.store.resolve(c.id)
  require("obelus.render").toggle_resolved()
  cursor(11)
  C.settle()
end)

-- ── inline bands (style = "inline": virt_lines) ───────────────────────────────
scenario("band_inline_short", function()
  local ctx = fresh({ render = { bands = { style = "inline" } } })
  short_thread(ctx, { sl = 4, el = 9, tag = "math", comment = "clamp could be a one-liner" })
  add(ctx, { sl = 13, status = "needs_response", comment = "needs a reply" })
  require("obelus.render").render_all()
  cursor(5)
  C.settle()
end)

scenario("band_inline_long", function()
  local ctx = fresh({ render = { bands = { style = "inline" } } })
  conversation(ctx, { sl = 2 })
  require("obelus.render").render_all()
  cursor(2)
  C.settle()
end)

scenario("band_inline_long_hints", function()
  local ctx = fresh({ render = { bands = { style = "inline" }, hints = true } })
  conversation(ctx, { sl = 2 })
  require("obelus.render").render_all()
  cursor(2)
  C.settle()
end)

scenario("band_inline_ask_draft", function()
  local ctx = fresh({ render = { bands = { style = "inline", mode = "all" } } })
  add(ctx, { sl = 4, ask = true, comment = "why not math.max(lo, math.min(x, hi))?" })
  local c = short_thread(ctx, { sl = 7, el = 8 })
  ctx.store.add_turn(c.id, "you", "draft reply mentioning @sample.lua and @missing.lua")
  require("obelus.render").render_all()
  cursor(1)
  C.settle()
end)

-- ── popup band style (the default): the rooted hover preview ──────────────────
scenario("band_popup_preview", function()
  local ctx = fresh()
  conversation(ctx, { sl = 11, el = 13 })
  require("obelus.render").render_all()
  cursor(12)
  C.settle()
end)

-- ── thread chat view ──────────────────────────────────────────────────────────
scenario("chat_popup", function()
  local ctx = fresh()
  local c = conversation(ctx, { sl = 11, el = 13 })
  require("obelus.render").render_all()
  cursor(11)
  local panel = require("obelus.panel")
  panel.open_thread(c.id, true)
  wait_chat(panel)
  C.settle()
end)

scenario("chat_popup_hints", function()
  local ctx = fresh({ render = { hints = true } })
  local c = short_thread(ctx, { sl = 11 })
  require("obelus.render").render_all()
  cursor(11)
  local panel = require("obelus.panel")
  panel.open_thread(c.id, true)
  wait_chat(panel)
  C.settle()
end)

scenario("chat_sidebar", function()
  local ctx = fresh({ mode = "sidebar" })
  local c = conversation(ctx, { sl = 11, el = 13 })
  require("obelus.render").render_all()
  cursor(11)
  local panel = require("obelus.panel")
  panel.open_thread(c.id, false)
  wait_chat(panel)
  C.settle()
end)

-- pinned before the chat view (api.open_chat) reused the chat's pieces: a
-- review reply with a multi-word Markdown link, a bare long URL and a numbered
-- list whose items wrap, in the sidebar chat
local LINKS_AGENT = table.concat({
  "See [the clamp design notes](https://example.invalid/notes/clamp), and the long",
  "write-up at https://example.invalid/a/very/long/path/that/goes/on/and/on/about/clamping/values for details.",
  "",
  "1. Validate `factor` before the loop and raise a clear error that names the bad value it was given.",
  "2. Clamp each input first, then scale it, so the output range stays the same for every caller.",
  "3. Document the behaviour in the module header.",
}, "\n")

scenario("chat_sidebar_links", function()
  local ctx = fresh({ mode = "sidebar" })
  local c = add(ctx, { sl = 11, el = 13 })
  ctx.store.add_turn(c.id, "agent", LINKS_AGENT)
  require("obelus.render").render_all()
  cursor(11)
  local panel = require("obelus.panel")
  panel.open_thread(c.id, false)
  wait_chat(panel)
  C.settle()
end)

-- pinned likewise: a popup chat whose history is taller than the popup, seated
-- at the bottom (the dimmed "<<<" handling of a mid-wrapped top line)
scenario("chat_popup_long", function()
  local ctx = fresh()
  local c = conversation(ctx, { sl = 11, el = 13 })
  ctx.store.add_turn(c.id, "you", "and the rounding? " .. string.rep("does clamping first change it ", 6))
  ctx.store.add_turn(c.id, "agent", LONG_AGENT .. "\n\n" .. LINKS_AGENT)
  require("obelus.render").render_all()
  cursor(11)
  vim.o.smoothscroll = true -- the user's value, which the popup inherits
  local panel = require("obelus.panel")
  panel.open_thread(c.id, true)
  wait_chat(panel)
  C.settle()
end)

-- ── threads sidebar panel (one representative list) ───────────────────────────
scenario("panel_list", function()
  local ctx = fresh({ mode = "sidebar" })
  short_thread(ctx, { sl = 4, tag = "math" })
  conversation(ctx, { sl = 11, el = 13 })
  local r = short_thread(ctx, { sl = 19 })
  ctx.store.resolve(r.id)
  add(ctx, { sl = 24, ask = true, comment = "is total ever nil?" })
  require("obelus.render").render_all()
  cursor(1)
  require("obelus.panel").open()
  C.settle()
end)

-- ── progress / spinner (frames frozen: see fresh()) ───────────────────────────
-- streaming into an inline band: eol spinner + the live (grey) agent turn
scenario("stream_inline_band", function()
  local ctx = fresh({ render = { bands = { style = "inline" } } })
  local c = short_thread(ctx, { sl = 11 })
  require("obelus.render").render_all()
  cursor(11)
  require("obelus").chat_send(c.id, "and for factor = -2?", "send")
  ctx.F.delta("Let me check `clamp`… ")
  ctx.F.block_start()
  ctx.F.delta("With `factor = -2` every value maps to **0**.")
  C.settle() -- the first (and only) progress tick renders frame 2 everywhere
end)

-- streaming with no text yet: the in-band "thinking" spinner
scenario("stream_inline_band_waiting", function()
  local ctx = fresh({ render = { bands = { style = "inline" } } })
  local c = short_thread(ctx, { sl = 11 })
  require("obelus.render").render_all()
  cursor(11)
  require("obelus").chat_send(c.id, "and for factor = -2?", "send")
  C.settle()
end)

-- streaming into the popup chat (in-box spinner, live turn)
scenario("stream_chat_popup", function()
  local ctx = fresh()
  local c = short_thread(ctx, { sl = 11 })
  require("obelus.render").render_all()
  cursor(11)
  local panel = require("obelus.panel")
  panel.open_thread(c.id, true)
  wait_chat(panel)
  require("obelus").chat_send(c.id, "and for factor = -2?", "send")
  ctx.F.delta("With `factor = -2` every value maps to **0**.")
  C.settle()
end)

-- a job for a thread whose file has no open buffer: the corner float
scenario("progress_corner", function()
  local ctx = fresh({ progress = { display = "corner" } })
  local c = short_thread(ctx, { sl = 11 })
  require("obelus.render").render_all()
  cursor(1)
  require("obelus").chat_send(c.id, "and for factor = -2?", "send")
  C.settle()
end)

-- finish: the brief ✓ on the worked line. Its 2000 ms clear is a virtual-clock
-- timer, so it is still pending at capture however long the host takes.
scenario("progress_finish_ok", function()
  local ctx = fresh({ render = { bands = { style = "inline" } } })
  local c = short_thread(ctx, { sl = 11 })
  require("obelus.render").render_all()
  cursor(11)
  require("obelus").chat_send(c.id, "and for factor = -2?", "send")
  ctx.F.delta("Every value maps to **0**.")
  C.settle()
  ctx.F.finish(true, "sess-1")
end)

-- …and 2000 virtual ms later the ✓ has cleared (the band stays, the eol mark goes)
scenario("progress_finish_cleared", function()
  local ctx = fresh({ render = { bands = { style = "inline" } } })
  local c = short_thread(ctx, { sl = 11 })
  require("obelus.render").render_all()
  cursor(11)
  require("obelus").chat_send(c.id, "and for factor = -2?", "send")
  ctx.F.delta("Every value maps to **0**.")
  C.settle()
  ctx.F.finish(true, "sess-1")
  C.advance(2000)
end)

-- ── composers ─────────────────────────────────────────────────────────────────
-- the quick-reply float (title "reply", footer hints on), with an @mention typed
scenario("compose_quick_reply_hints", function()
  local ctx = fresh({ render = { bands = { style = "inline" }, hints = true } })
  local c = short_thread(ctx, { sl = 11 })
  require("obelus.render").render_all()
  cursor(11)
  require("obelus").quick_reply(c.id)
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "look at @sample.lua and @nope.lua please" })
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
  C.settle()
end)

-- the new-comment composer (hints off), via the user-facing entry point
scenario("compose_comment", function()
  fresh()
  cursor(14)
  require("obelus").comment() -- the real entry point: capture.comment_normal
  C.settle()
end)

-- ── obelus.api: an extension backend's non-file buffer, and the approve prompt ──
local GUIDE = {
  "# Recursion",
  "",
  "A recursive function calls itself on a smaller input.",
  "Every recursion needs a base case that stops it.",
  "",
  "Example: factorial(n) = n * factorial(n - 1)",
}

-- an in-memory backend owning "memo://" buffers, seeded with `threads`; shows
-- "memo://guide/recursion" in the current window. ctx.sends collects each turn's
-- emit callback so a scenario can stream into it. opts.turn_events registers it
-- with the display-only events; opts.file_buffer shows the guide in an ordinary
-- (buftype "") buffer, which the margin view needs.
local function memo_guide(ctx, threads, opts)
  opts = opts or {}
  ctx.sends = {}
  require("obelus.api").register_backend({
    turn_events = opts.turn_events,
    name = "memo",
    schemes = { "memo" },
    match = function(b)
      return vim.api.nvim_buf_get_name(b):match("^memo://") ~= nil
    end,
    store = {
      list = function()
        return vim.deepcopy(threads)
      end,
      create = function(_, new)
        return { id = "new", range = new.range, turns = { { author = "you", text = new.text } } }
      end,
      update = function() end,
      delete = function() end,
      resolve = function() end,
    },
    transport = {
      send = function(_, emit)
        ctx.sends[#ctx.sends + 1] = emit
      end,
    },
  })
  local buf = vim.api.nvim_create_buf(true, not opts.file_buffer)
  vim.api.nvim_buf_set_name(buf, "memo://guide/recursion")
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, GUIDE)
  if opts.file_buffer then
    vim.bo[buf].modified = false -- as a backend's freshly loaded page
  end
  vim.api.nvim_set_current_buf(buf)
  return buf
end

local MEMO_THREAD = {
  id = 1,
  range = { sl = 4, el = 4 },
  turns = {
    { author = "you", text = "what counts as a base case here?" },
    { author = "agent", text = "The input where the answer is **known** without recursing: `factorial(0) = 1`." },
  },
}

-- a backend thread rendered as an inline band on the backend's buffer
scenario("api_backend_band", function()
  local ctx = fresh({ render = { bands = { style = "inline" } } })
  memo_guide(ctx, { MEMO_THREAD })
  cursor(4)
  C.settle()
end)

-- the popup thread view of a backend thread, with a reply streaming in through
-- the backend's transport (spinner labelled with the backend's name)
scenario("api_backend_thread_stream", function()
  local ctx = fresh()
  memo_guide(ctx, { MEMO_THREAD })
  cursor(4)
  local panel = require("obelus.panel")
  panel.open_thread("api:memo:1", true)
  wait_chat(panel)
  require("obelus").chat_send("api:memo:1", "and for fibonacci?", "send")
  ctx.sends[1]({ type = "start" })
  ctx.sends[1]({ type = "delta", text = "Two base cases: `fib(0) = 0` and `fib(1) = 1`." })
  C.settle()
end)

-- the approve prompt as it first appears: unfocused, Deny selected
scenario("api_approve_prompt", function()
  fresh()
  require("obelus.api").approve({
    summary = "Write 3 flashcards to the deck 'recursion'",
    details = "base case · recursive case · stack depth",
    on_result = function() end,
  })
  C.settle()
end)

-- the review's blocked-loop case, with a real UI: focus, queue `a` (typeahead and
-- pending input), block the loop past the unarmed window, let it arm, then run
-- what is left of the typeahead. The prompt must still be open, focused and
-- undecided (a decision would show as a notification and close the float).
scenario("api_approve_queued_typeahead", function()
  fresh()
  require("obelus.api").approve({
    summary = "Write 3 flashcards to the deck 'recursion'",
    on_result = function(v)
      vim.notify("approval result: " .. tostring(v))
    end,
  })
  C.settle()
  assert(require("obelus.api").approve_focus(), "focus failed")
  vim.api.nvim_feedkeys("a", "t", false)
  vim.api.nvim_input("a")
  vim.uv.sleep(750)
  C.advance(700) -- the unarmed window's timer: drain, then a scheduled drain + arm
  C.settle()
  assert(require("obelus.approve")._active().armed, "prompt did not arm")
  vim.api.nvim_feedkeys("", "x", false)
  C.settle()
end)

-- Enter typed (processed normally) while the focused prompt is still UNARMED
-- denies at once, like Esc/q/<C-c> (Luodda parity): the float is gone and the
-- decision shows as a notification
scenario("api_approve_enter_unarmed", function()
  fresh()
  require("obelus.api").approve({
    summary = "Write 3 flashcards to the deck 'recursion'",
    on_result = function(v)
      vim.notify("approval result: " .. tostring(v))
    end,
  })
  C.settle()
  assert(require("obelus.api").approve_focus(), "focus failed")
  assert(not require("obelus.approve")._active().armed, "should still be unarmed")
  vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
  C.settle()
end)

-- a caller's own focus instruction (focus_hint) in place of :ObelusApprove
scenario("api_approve_focus_hint", function()
  fresh()
  require("obelus.api").approve({
    summary = "Write 3 flashcards to the deck 'recursion'",
    focus_hint = ",A / :Luodda approve",
    on_result = function() end,
  })
  C.settle()
end)

-- ── margin view (:ObelusMargin): pinned as it behaves today ───────────────────
-- The margin is a split pane right of the source window, with one card per
-- visible thread, stacked around the active card (the one at the cursor).
-- Opened through the user command, as a person does.
local function open_margin()
  vim.cmd("ObelusMargin on")
  C.settle()
  local s = require("obelus.margin")._state()
  assert(s and vim.api.nvim_win_is_valid(s.win), "margin did not open")
  return s
end

-- (a) one comment: one card, active, with its connector to line 11
scenario("margin_one_comment", function()
  local ctx = fresh()
  add(ctx, { sl = 11 })
  require("obelus.render").render_all()
  cursor(11)
  open_margin()
  C.settle()
end)

-- (b) many comments: the active card at the cursor, the rest stacked up and
-- down from it, and what does not fit counted in the top/bottom indicators
scenario("margin_stacked_cards", function()
  local ctx = fresh()
  for _, l in ipairs({ 2, 4, 5, 7, 9, 11, 12, 13, 16, 19, 21, 24, 27 }) do
    add(ctx, { sl = l, comment = "note on line " .. l .. ": check the bounds here" })
  end
  require("obelus.render").render_all()
  cursor(12)
  open_margin()
  C.settle()
end)

-- (c) an ask (AI) thread with an answered turn, next to a plain comment
scenario("margin_ai_thread_answered", function()
  local ctx = fresh()
  local c = add(ctx, { sl = 4, el = 9, ask = true, comment = "why not math.max(lo, math.min(x, hi))?" })
  ctx.store.add_turn(
    c.id,
    "agent",
    "Same result: `math.max(lo, math.min(x, hi))` is the one-liner; the branch form reads more plainly."
  )
  add(ctx, { sl = 14, comment = "clamp could be inlined" })
  require("obelus.render").render_all()
  cursor(5)
  open_margin()
  C.settle()
end)

-- (d) <Tab> in the margin pane expands the active card (the long thread)
scenario("margin_card_expanded", function()
  local ctx = fresh()
  conversation(ctx, { sl = 11, el = 13 })
  add(ctx, { sl = 19, comment = "sum could use a fold" })
  require("obelus.render").render_all()
  cursor(11)
  local s = open_margin()
  vim.api.nvim_set_current_win(s.win)
  vim.api.nvim_feedkeys(vim.keycode("<Tab>"), "x", false)
  C.settle()
  assert(s.expanded[next(s.expanded)], "the card did not expand")
end)

-- (e) the inline composer opened on the active card (the margin's reply key),
-- with text typed: it sits inside the card and follows it
scenario("margin_inline_composer", function()
  local ctx = fresh()
  short_thread(ctx, { sl = 11 })
  add(ctx, { sl = 19, comment = "sum could use a fold" })
  require("obelus.render").render_all()
  cursor(11)
  local s = open_margin()
  require("obelus.margin").action("reply", s.source)
  C.settle()
  assert(s.composing and vim.api.nvim_win_is_valid(s.composing.win), "the composer did not open")
  vim.api.nvim_buf_set_lines(s.composing.buf, 0, -1, false, { "so factor = -2 maps everything to 0?" })
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = s.composing.buf })
  C.settle()
end)

-- (f) a reply streaming into a margin card (fake transport)
scenario("margin_stream_reply", function()
  local ctx = fresh()
  local c = short_thread(ctx, { sl = 11 })
  require("obelus.render").render_all()
  cursor(11)
  open_margin()
  require("obelus").chat_send(c.id, "and for factor = -2?", "send")
  ctx.F.delta("Let me check `clamp`… ")
  ctx.F.block_start()
  ctx.F.delta("With `factor = -2` every value maps to **0**.")
  C.settle()
end)

-- (g) the margin opened, then closed with :ObelusMargin off: what stays
-- behind (windows, extmarks, and the registry diff against setup) is pinned
scenario("margin_closed_again", function()
  local ctx = fresh()
  short_thread(ctx, { sl = 11 })
  add(ctx, { sl = 19, comment = "sum could use a fold" })
  require("obelus.render").render_all()
  cursor(11)
  local s = open_margin()
  vim.cmd("ObelusMargin off")
  C.settle()
  assert(not vim.api.nvim_win_is_valid(s.win), "the margin pane is still open")
  assert(require("obelus.margin")._state() == nil, "the margin session is still there")
end)

-- ── obelus.api turn events: display-only rows beside a backend's reply ─────────
-- The memo backend registers with turn_events; every scenario streams through
-- the fake transport (ctx.sends) on the virtual clock.

-- waiting for the answer: a notice, a tool line and the model's thinking above
-- the "thinking…" row
local function events_waiting(ctx)
  require("obelus").chat_send("api:memo:1", "and for fibonacci?", "send")
  local emit = ctx.sends[1]
  emit({ type = "start" })
  emit({ type = "notice", text = "switched to another provider" })
  emit({ type = "tool", operation = "fetch", url = "https://example.invalid/fib" })
  emit({
    type = "thinking",
    text = "Fibonacci has two base cases, fib(0) and fib(1); each call recurses on n - 1 and n - 2, "
      .. "so both are needed or the recursion never stops for n = 1.",
  })
  C.settle()
end

-- answered: the lines from before the answer above it, a later one below it
local function events_answered(ctx)
  require("obelus").chat_send("api:memo:1", "and for fibonacci?", "send")
  local emit = ctx.sends[1]
  emit({ type = "start" })
  emit({ type = "notice", text = "switched to another provider" })
  emit({ type = "thinking", text = "Two base cases." })
  emit({ type = "delta", text = "Two base cases: `fib(0) = 0` and `fib(1) = 1`." })
  emit({ type = "tool", operation = "search" })
  emit({ type = "done" })
  C.settle()
end

-- failed: the partial reply is dropped, the message is a draft again, and the
-- tool line and the short error message stay under the thread
local function events_failed(ctx)
  require("obelus").chat_send("api:memo:1", "and for fibonacci?", "send")
  local emit = ctx.sends[1]
  emit({ type = "start" })
  emit({ type = "tool", operation = "open", url = "https://example.invalid/fib" })
  emit({ type = "delta", text = "Two base" })
  emit({ type = "error", message = "provider overloaded\nretry in a minute" })
  C.settle()
end

local function events_panel(fill)
  return function()
    local ctx = fresh()
    memo_guide(ctx, { MEMO_THREAD }, { turn_events = true })
    cursor(4)
    local panel = require("obelus.panel")
    panel.open_thread("api:memo:1", true)
    wait_chat(panel)
    fill(ctx)
  end
end

local function events_margin(fill)
  return function()
    local ctx = fresh()
    memo_guide(ctx, { MEMO_THREAD }, { turn_events = true, file_buffer = true })
    cursor(4)
    open_margin()
    fill(ctx)
  end
end

scenario("api_events_panel_waiting", events_panel(events_waiting))
scenario("api_events_panel_answered", events_panel(events_answered))
scenario("api_events_panel_failed", events_panel(events_failed))
scenario("api_events_margin_waiting", events_margin(events_waiting))
scenario("api_events_margin_answered", events_margin(events_answered))
scenario("api_events_margin_failed", events_margin(events_failed))

-- the margin opened on the backend's own nofile buffer (not a file buffer): the
-- backend owns it, so the margin accepts it
scenario("api_margin_backend_nofile", function()
  local ctx = fresh()
  memo_guide(ctx, { MEMO_THREAD })
  assert(vim.bo.buftype == "nofile", "the memo guide is not a nofile buffer")
  cursor(4)
  open_margin()
  C.settle()
end)

-- the inline band on the backend's buffer, with the reply answered
scenario("api_events_band_answered", function()
  local ctx = fresh({ render = { bands = { style = "inline" } } })
  memo_guide(ctx, { MEMO_THREAD }, { turn_events = true })
  cursor(4)
  events_answered(ctx)
end)

-- ── obelus.api.open_chat: a backend chat in a window the caller made ───────────
-- The memo backend serves chats through store.get_chat (ctx.chats: id -> chat);
-- ctx.sends collects each turn's emit, as memo_guide's does.
local MEMO_CHAT = {
  id = "s1",
  turns = {
    { author = "you", text = "what counts as a base case here?", turn_id = "u1" },
    { author = "agent", text = "The input where the answer is **known** without recursing: `factorial(0) = 1`." },
  },
}

local function memo_chats(ctx, chats, opts)
  opts = opts or {}
  ctx.sends = {}
  ctx.chats = chats
  require("obelus.api").register_backend({
    turn_events = opts.turn_events,
    name = "memo",
    schemes = { "memo" },
    match = function(b)
      return vim.api.nvim_buf_get_name(b):match("^memo://") ~= nil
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
      send = function(_, emit)
        ctx.sends[#ctx.sends + 1] = emit
      end,
    },
  })
end

-- open chat `id` in the window `win` (the caller's), as Luodda would
local function open_chat(id, win, over)
  local h, why = require("obelus.api").open_chat(vim.tbl_extend("force", {
    backend = "memo",
    id = id,
    win = win,
    title = "study chat",
    header = { "study mode · cautious" },
    agent_name = "tutor",
  }, over or {}))
  assert(h, why)
  C.settle()
  return h
end

local function right_split(frac)
  vim.cmd("botright vsplit")
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_width(win, math.floor(vim.o.columns * (frac or 0.5)))
  return win
end

-- an answered chat in a caller vsplit, with a header and a title
scenario("api_chat_split", function()
  local ctx = fresh()
  memo_chats(ctx, { s1 = MEMO_CHAT })
  open_chat("s1", right_split())
  C.settle()
end)

-- three typed lines in the reply box: no prompt sign, the box grows to fit
scenario("api_chat_reply_multiline", function()
  local ctx = fresh()
  memo_chats(ctx, { s1 = MEMO_CHAT })
  local h = open_chat("s1", right_split())
  local buf = h.bufs().input
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
    "so the base case is the smallest input,",
    "and every call has to move towards it?",
    "what about two base cases?",
  })
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
  C.settle()
end)

-- each look (opts.look) with the reply box's rows of a narrow study chat
-- (opts.box_rows): empty (one row), three lines (growing) and fifteen lines
-- (at its cap: 10 rows, or fewer where the history keeps 10)
for _, look in ipairs({ "plain", "bubbles" }) do
  for _, case in ipairs({ { "empty", 0 }, { "growing", 3 }, { "cap", 15 } }) do
    scenario("api_chat_look_" .. look .. "_" .. case[1], function()
      local ctx = fresh()
      memo_chats(ctx, { s1 = MEMO_CHAT })
      local h = open_chat("s1", right_split(), { look = look, box_rows = { min = 1, max = 10, history = 10 } })
      local lines = {}
      for i = 1, case[2] do
        lines[i] = "line " .. i .. " of an invented reply that is long enough to wrap in a narrow box"
      end
      local buf = h.bufs().input
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, #lines > 0 and lines or { "" })
      vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
      C.settle()
      -- the cursor on the last line, as after typing: the box shows its end
      vim.api.nvim_win_set_cursor(vim.fn.bufwinid(buf), { math.max(#lines, 1), 0 })
      C.settle()
    end)
  end
end

-- a 12-item numbered plan whose items wrap: hanging indent, no ">" quotes
local PLAN = { "**Plan proposal 1**", "" }
for i = 1, 12 do
  PLAN[#PLAN + 1] = string.format(
    "%d. read: chapter %d of the invented recursion notes, then write the %s exercise and check it against the tests",
    i,
    i,
    i % 2 == 0 and "short" or "longer"
  )
end

scenario("api_chat_plan_wrap", function()
  local ctx = fresh()
  memo_chats(ctx, {
    s1 = {
      id = "s1",
      turns = {
        { author = "you", text = "plan the week for me", turn_id = "u1" },
        { author = "agent", text = table.concat(PLAN, "\n") },
      },
    },
  })
  open_chat("s1", right_split(0.6))
  C.settle()
end)

-- two views at once: one waiting (a notice, a tool line and the thinking above
-- "thinking…"), one failed (its tool line and the error message under it)
scenario("api_chat_events", function()
  local ctx = fresh()
  memo_chats(ctx, { s1 = MEMO_CHAT, s2 = vim.tbl_extend("force", vim.deepcopy(MEMO_CHAT), { id = "s2" }) }, {
    turn_events = true,
  })
  local left = right_split()
  local h1 = open_chat("s1", left)
  vim.api.nvim_set_current_win(left)
  vim.cmd("vsplit")
  local h2 = open_chat("s2", vim.api.nvim_get_current_win(), { title = "second chat" })
  h1.send("and for fibonacci?")
  local e1 = ctx.sends[1]
  e1({ type = "start" })
  e1({ type = "notice", text = "switched to another provider" })
  e1({ type = "tool", operation = "fetch", url = "https://example.invalid/fib" })
  e1({ type = "thinking", text = "Fibonacci has two base cases, fib(0) and fib(1)." })
  h2.send("and for fibonacci?")
  local e2 = ctx.sends[2]
  e2({ type = "start" })
  e2({ type = "tool", operation = "search" })
  e2({ type = "delta", text = "Two base" })
  e2({ type = "error", message = "provider overloaded\nretry in a minute" })
  C.settle()
end)

-- the same chat in a caller's bordered float with a short history: the reply box
-- sits right under the last turn's divider (no blank row above it)
scenario("api_chat_float", function()
  local ctx = fresh()
  memo_chats(ctx, { s1 = MEMO_CHAT })
  local width, height = math.floor(vim.o.columns * 0.7), math.floor(vim.o.lines * 0.7)
  local win = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true, {
    relative = "editor",
    row = 1,
    col = math.floor((vim.o.columns - width) / 2),
    width = width,
    height = height,
    border = "rounded",
    style = "minimal",
  })
  local h = open_chat("s1", win)
  local cfg = vim.api.nvim_win_get_config(vim.fn.bufwinid(h.bufs().input))
  local first_reserved = vim.api.nvim_buf_line_count(h.bufs().history) - (cfg.height + 2) + 1
  local tw = vim.fn.screenpos(win, first_reserved, 1).row - vim.fn.getwininfo(win)[1].winrow - 1
  assert(cfg.row == tw, "the reply box is not on the reserved rows: row " .. cfg.row .. ", want " .. tw)
  C.settle()
end)

-- a failed turn: its message is back in the reply box (<CR> retries it under the
-- same turn_id), and the long error wraps instead of being cut at the width
scenario("api_chat_failed_retry", function()
  local ctx = fresh()
  memo_chats(ctx, { s1 = MEMO_CHAT }, { turn_events = true })
  local h = open_chat("s1", right_split())
  h.send("and for fibonacci?")
  ctx.sends[1]({ type = "start" })
  ctx.sends[1]({ type = "notice", text = "the provider asked to sign in again before it answers this chat" })
  ctx.sends[1]({
    type = "error",
    message = "you are signed out: run the sign-in command in a terminal, follow the link it prints, "
      .. "then come back here and send your message again",
  })
  C.settle()
  assert(vim.api.nvim_buf_get_lines(h.bufs().input, 0, -1, false)[1] == "and for fibonacci?", "the box is empty")
end)

-- chat_sidebar's review chat and a chat view open at once, both streaming
scenario("api_chat_beside_review", function()
  local ctx = fresh({ mode = "sidebar" })
  local c = conversation(ctx, { sl = 11, el = 13 })
  require("obelus.render").render_all()
  cursor(11)
  local panel = require("obelus.panel")
  panel.open_thread(c.id, false)
  wait_chat(panel)
  memo_chats(ctx, { s1 = MEMO_CHAT })
  vim.api.nvim_set_current_win(vim.fn.bufwinid(ctx.buf))
  vim.cmd("belowright split")
  local h = open_chat("s1", vim.api.nvim_get_current_win())
  require("obelus").chat_send(c.id, "and for factor = -2?", "send")
  ctx.F.delta("With `factor = -2` every value maps to **0**.")
  h.send("and for fibonacci?")
  ctx.sends[1]({ type = "start" })
  ctx.sends[1]({ type = "delta", text = "Two base cases: `fib(0) = 0` and `fib(1) = 1`." })
  C.settle()
end)

-- a reply with links (a long one, one in a numbered item, one in **bold**): each
-- shows its title, wrapped by it; the addresses are behind keys.chat.open_link
local LINKS_CHAT = {
  id = "s1",
  turns = {
    { author = "you", text = "where do I start?", turn_id = "u1" },
    {
      author = "agent",
      text = table.concat({
        "Read [Search on the answer, not the array](https://example.invalid/blog/search-on-the-answer-not-the-array)"
          .. " before the quiz.",
        "",
        "1. read: [Binary search, the long introduction to invariants](https://example.invalid/reading) today",
        "- [first](https://example.invalid/a) and **[second](https://example.invalid/b)** for later",
      }, "\n"),
    },
  },
}

scenario("api_chat_links", function()
  local ctx = fresh()
  memo_chats(ctx, { s1 = LINKS_CHAT })
  open_chat("s1", right_split())
  C.settle()
end)

-- the same in the session's plain look (:ObelusTransparent): no fill, the link
-- colour and underline stay
scenario("api_chat_links_plain", function()
  local ctx = fresh()
  memo_chats(ctx, { s1 = LINKS_CHAT })
  vim.cmd("ObelusTransparent on")
  open_chat("s1", right_split())
  C.settle()
end)

-- ── setup / keymap registration path ──────────────────────────────────────────
scenario("registration", function()
  fresh()
end, { kind = "registration", sizes = { { 80, 24 } } })

-- ── harness self-tests (hidden: run only when OBELUS_UI_ONLY names them exactly;
-- see tests/ui/selftest.sh). Never part of the baseline suite.
scenario("_selftest_hang", function()
  -- an unresponsive child: the parent's guard (or the supervisor) must stop it.
  -- OBELUS_UI_HANG_MAX_MS bounds the loop so a self-test that FAILS to stop it
  -- (e.g. under a teardown mutation) cannot leave it running for ever.
  local max = tonumber(vim.env.OBELUS_UI_HANG_MAX_MS or "")
  local deadline = max and vim.uv.hrtime() + max * 1e6
  while not deadline or vim.uv.hrtime() < deadline do
  end
  os.exit(0)
end, { hidden = true, sizes = { { 80, 24 } } })

scenario("_selftest_error", function()
  error("deliberate scenario failure")
end, { hidden = true, sizes = { { 80, 24 } } })

function S.run(name)
  for _, sc in ipairs(S.list) do
    if sc.name == name then
      sc.fn()
      return true
    end
  end
  error("unknown scenario " .. name)
end

return S
