-- obelus.api: the public extension API (see :h obelus-api-extension).
--
-- Two parts, both additive — with no backend registered and no prompt open,
-- obelus behaves exactly as it does without this module:
--   * register_backend{ name, match, store, transport }: obelus's comment,
--     thread and composer UI on buffers that are NOT ordinary files (e.g.
--     "luodda://guide/*"). Threads on a matched buffer live in the backend's
--     store (never in obelus's JSONL) and turns go through the backend's
--     transport. obelus's own transports never run on them (fail closed — see
--     store.agent_eligible, which also quarantines records on a scheme a
--     backend ever claimed: obelus.claims, persisted across restarts).
--   * approve{ summary, details?, on_result }: a keyboard-driven Approve/Deny
--     float where every non-approve exit (and no UI at all) is Deny.
--
-- Threads of a backend are MIRRORED into obelus's in-memory store as ordinary
-- records carrying `backend` (the backend name) and `backend_id`, so the existing
-- bands, thread view, spinner and composer render them unchanged. Turns the
-- backend reported are `committed` (immutable, never a draft); an unsent reply is
-- a separate local draft turn after them. One-line hooks in store.lua and
-- transport forward mutations here; each is a no-op unless this module is loaded
-- and a record carries `backend`.
--
-- Every registration and every send carries a generation token: replacing or
-- unregistering a backend (or reloading the store) cancels and invalidates its
-- work, and a callback only changes anything while it still owns both the record
-- and the job.
local M = {}

M.version = "0.1.0"

-- What this obelus supports, for feature detection without touching private
-- UI: read it by key (`api.capabilities.approval_handle`). ADVISORY: any Lua
-- code in this process can change module tables, so a flag detects a feature,
-- it does not attest it. The metatable below only guards against mistakes.
local CAPABILITIES = {
  approval_focus_hint = true, -- approve{ focus_hint = "…" }
  approval_handle = true, -- approve{} returns { cancel(), focus() } scoped to that prompt
  approval_on_open = true, -- approve{ on_open = fun(handle) }
  transport_cancel_reason = true, -- send()'s cancel is called with { reason = "user"|"invalidate" }
  -- a backend registered with turn_events = true may emit "thinking", "tool" and
  -- "notice", and an "error" with a short `message`: shown as display-only rows
  turn_events = true,
  chat_view = true, -- api.open_chat{} and a backend's optional store.get_chat (:h obelus-api-chat)
  chat_look = true, -- api.open_chat{ look = "plain"|"bubbles" }
  chat_box_rows = true, -- api.open_chat{ box_rows = { min?, max?, history? } }
}
M.capabilities = setmetatable({}, {
  __index = CAPABILITIES,
  __newindex = function()
    error("obelus.api.capabilities is read-only", 2)
  end,
  __metatable = false, -- getmetatable() can't reach (and so unfreeze) it
})

---@class obelus.api.Range
---@field sl integer first line (1-based)
---@field el integer last line (1-based, inclusive)
---@field sc? integer first column (1-based) for a charwise range
---@field ec? integer last column (1-based, inclusive) for a charwise range

---@class obelus.api.Turn
---@field author "you"|"agent"
---@field text string
---@field turn_id? string a user turn's id (from obelus's request or create); needed to answer it later

---@class obelus.api.Thread
---@field id string|integer the backend's own stable id
---@field range obelus.api.Range
---@field kind? "line"|"char" (default: "char" when range.sc is set, else "line")
---@field turns? obelus.api.Turn[] the committed conversation, oldest first; turns[1] is the comment
---@field text? string the comment text, when `turns` is absent
---@field status? "open"|"resolved"
---@field ask? boolean an ask-mode question rather than a note

---@class obelus.api.NewThread
---@field range obelus.api.Range
---@field kind "line"|"char"
---@field text string the comment text
---@field turn_id string the comment's (first user turn's) id; store it with the turn
---@field selected_text string[] the buffer text the range covers
---@field ask? boolean

---@class obelus.api.Store
---@field list fun(bufnr: integer): obelus.api.Thread[]
---@field create fun(bufnr: integer, new: obelus.api.NewThread): obelus.api.Thread must return the stored thread (with id)
---@field update fun(id: string, fields: { text: string }) edit the comment text (turns[1])
---@field delete fun(id: string)
---@field resolve fun(id: string, resolved: boolean)
---@field get_chat? fun(id: string): obelus.api.Chat|nil a chat no buffer lines anchor (api.open_chat)

---@class obelus.api.Chat what a backend's store.get_chat returns
---@field id string|integer the backend's chat id
---@field turns obelus.api.Turn[] the committed conversation, oldest first (may be empty)
---@field closed? string set when the chat can take no more turns: the reason, one line

---@class obelus.api.TurnRequest
---@field id string the thread's backend id; the backend owns the history and replays it
---@field turn_id string the user turn's stable id: the SAME for every retry of that turn
---@field text string the user turn's text
--
-- Backends must be idempotent on turn_id. For a request:
--   * turn_id not stored yet: store the user turn under it, then answer it;
--   * turn_id stored, not answered: do not store it again — only answer it;
--   * turn_id stored and answered: do not store or answer again — emit "done"
--     with the stored answer.
-- So every retry is safe:
--   accepted then done      the reply is committed with the turn (normal case);
--   accepted, answer failed "error": the message stays a draft with the SAME
--                           turn_id; a retry only asks for the answer. After a
--                           refresh the stored turn replaces the draft (matched
--                           by turn_id, never by text) and a dispatch answers it;
--   cancel                  the draft keeps its turn_id; a retry is safe whether
--                           or not the backend had stored the turn;
--   lost acknowledgement    (send threw, no events, editor gone): a retry with
--                           the same turn_id is safe.
-- Editing a draft after it was sent gives it a NEW turn_id (a new message).

---@alias obelus.api.Event
---| { type: "start" }
---| { type: "delta", text: string }  appended to the reply
---| { type: "done", text?: string }  the final reply (default: the deltas so far)
---| { type: "error", message?: string } the message is ignored (obelus shows a fixed one) unless the backend registered with turn_events
---| { type: "thinking", text: string } turn_events only: the model's thinking, shown while no reply text has arrived
---| { type: "tool", operation: string, url?: string } turn_events only: one tool line
---| { type: "notice", text: string }  turn_events only: one notice line

---@class obelus.api.Transport
---@field send fun(req: obelus.api.TurnRequest, emit: fun(ev: obelus.api.Event)): (fun(info: { reason: "user"|"invalidate" })|nil) may return a cancel function

---@class obelus.api.Backend
---@field name string unique, [%w_-]+
---@field match fun(bufnr: integer): boolean
---@field store obelus.api.Store
---@field transport obelus.api.Transport
---@field label? string shown on the spinner (default: name)
---@field turn_events? boolean opt in to the display-only events (capabilities.turn_events)
---@field schemes string[] the URI schemes this backend owns (lowercase, e.g. { "luodda" }); claimed and persisted

local backends = {} ---@type table<string, table> name -> registration (with .gen)
local order = {} ---@type string[] registration order; first match wins
local synced = {} ---@type table<integer, integer> bufnr -> generation it was listed under
local inflight = {} ---@type table<string, table> record id -> its send state
local chats = {} ---@type table<string, table> record id -> a chat view's record (api.open_chat)
local gen_seq = 0
local augroup

local turn_seq = 0
---A fresh, unique client turn id.
function M._new_turn_id()
  turn_seq = turn_seq + 1
  return string.format("t-%d-%x-%x-%d", vim.uv.os_getpid(), vim.uv.hrtime(), math.random(0, 0x7fffffff), turn_seq)
end

local function next_gen()
  gen_seq = gen_seq + 1
  return gen_seq
end

local function notify_failure(name, what)
  -- FIXED text: a backend's own error text reaches the screen only from a
  -- turn_events backend, as its neutralized, bounded, labelled `message` (see
  -- settle), never as anything that could be mistaken for a reply
  vim.notify(string.format("obelus: the %s backend %s", name, what), vim.log.levels.ERROR)
end

local function abspath(bufnr)
  local name = vim.api.nvim_buf_get_name(bufnr)
  return name ~= "" and vim.fn.fnamemodify(name, ":p") or nil
end

local function buf_for_file(file)
  if not file then
    return nil
  end
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) and abspath(b) == file then
      return b
    end
  end
end

---True when at least one backend is registered.
function M._active()
  return #order > 0
end

-- The registration that owns `bufnr`: name, registration — or nil. A `match`
-- that throws counts as a match (fail closed). match() is EXTERNAL code: if it
-- replaced or removed its own registration (or the buffer), its answer is
-- stale and discarded; the third result is then true.
local function owner_of(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return nil
  end
  local stale = false
  for _, name in ipairs(vim.deepcopy(order)) do
    local b = backends[name]
    if b then
      local bufname = vim.api.nvim_buf_get_name(bufnr)
      local ok, hit = pcall(b.match, bufnr)
      local same = backends[name] == b
        and vim.api.nvim_buf_is_valid(bufnr)
        and vim.api.nvim_buf_get_name(bufnr) == bufname
      if not same then
        stale = true -- the answer belongs to a registration (or buffer) that is gone
      elseif not ok or hit then
        return name, b
      end
    end
  end
  return nil, nil, stale
end

---The name of the backend that owns `bufnr`, or nil. A `match` that throws
---counts as a match (fail closed).
---@param bufnr? integer
---@return string|nil
function M.backend_for(bufnr)
  bufnr = (bufnr == nil or bufnr == 0) and vim.api.nvim_get_current_buf() or bufnr
  return (owner_of(bufnr))
end

-- The live registration owning mirror `c` — nil once it was replaced/removed.
local function owner(c)
  local b = c and c.backend and backends[c.backend]
  if b and c._api_gen == b.gen and c.backend_id then
    return b
  end
end

local function mirror_id(name, bid)
  return "api:" .. name .. ":" .. bid
end

local function valid_range(r)
  return type(r) == "table" and type(r.sl) == "number" and type(r.el) == "number" and r.sl >= 1 and r.el >= r.sl
end

-- A backend thread as an obelus store record (nil if malformed). Every turn is
-- committed: the backend reported it, so it is history, never a draft.
local function to_record(b, bufnr, file, t)
  if type(t) ~= "table" or (type(t.id) ~= "string" and type(t.id) ~= "number") or not valid_range(t.range) then
    return nil
  end
  local turns = {}
  for _, turn in ipairs(type(t.turns) == "table" and t.turns or {}) do
    if type(turn) == "table" and (turn.author == "you" or turn.author == "agent") and type(turn.text) == "string" then
      turns[#turns + 1] = {
        author = turn.author,
        text = turn.text,
        committed = true,
        turn_id = type(turn.turn_id) == "string" and turn.turn_id ~= "" and turn.turn_id or nil,
      }
    end
  end
  if #turns == 0 and type(t.text) == "string" then
    turns[1] = { author = "you", text = t.text, committed = true }
  end
  if #turns == 0 or turns[1].author ~= "you" then
    return nil
  end
  local r = t.range
  local kind = (t.kind == "char" or t.kind == "line") and t.kind or (r.sc and "char" or "line")
  local status = t.status == "resolved" and "resolved" or "open"
  local agent_last
  for _, turn in ipairs(turns) do
    if turn.author == "agent" then
      agent_last = turn.text
    end
  end
  return {
    id = mirror_id(b.name, tostring(t.id)),
    backend = b.name,
    backend_id = tostring(t.id),
    file = file,
    range = { sl = r.sl, el = r.el, sc = kind == "char" and r.sc or nil, ec = kind == "char" and r.ec or nil },
    kind = kind,
    selected_text = vim.api.nvim_buf_get_lines(bufnr, r.sl - 1, r.el, false),
    comment = turns[1].text,
    turns = turns,
    last_result = agent_last,
    status = status,
    ask = t.ask == true or nil,
    created_at = os.time(),
    _api_status = status,
    _api_gen = b.gen,
  }
end

-- the local, unsent draft of a mirror: its trailing uncommitted "you" turn
local function draft_of(c)
  local tail = c.turns and c.turns[#c.turns]
  if tail and tail.author == "you" and not tail.committed then
    return tail
  end
end

-- ── turn events (display only) ────────────────────────────────────────────────
-- What a turn_events backend reports beside its reply: the model's thinking,
-- tool lines, notices and a short error message. DISPLAY ONLY: kept here, in
-- memory, per record id, never in the record's turns, never written anywhere,
-- never in a transport request (the backend owns its history and replay).
-- They belong to ONE turn, named by the user turn's turn_id (stable across a
-- refresh): they show only with the agent turn right after that user turn, or,
-- for a failed turn, under that user turn while it is still the last, unanswered
-- turn. Never on any other turn: when the turn is gone they are dropped. A new
-- send on the thread clears them; so do cancel, invalidation, removal, a store
-- reload, a refresh that no longer lists the turn, and replacing or
-- unregistering the backend.

M._META = {
  thinking_bytes = 8 * 1024, -- the latest thinking kept, in bytes
  field_chars = 300, -- an operation, url, notice or error message, in characters
  field_bytes = 64 * 1024, -- read of a field at most (cut at a character boundary, then "…")
  rows = 20, -- tool and notice lines kept per reply; later ones are dropped
  thinking_rows = 8, -- thinking rows shown (the latest)
}

local meta = {} ---@type table<string, table> record id -> { st, b, turn_id, rows, thinking?, cut?, failed?, error? }

-- Untrusted text to one plain line: controls (C0, DEL, C1, line and paragraph
-- separators, so also newlines and tabs) become spaces; every other code point
-- obelus.approve refuses in a focus hint (format controls: bidi embeddings,
-- overrides, isolates and marks, zero-width characters, the BOM, tag characters)
-- is dropped; runs of spaces collapse. Invalid UTF-8 bytes are read as single
-- code points, so a stray C1 byte becomes a space too.
local function neutral(s)
  local forbidden = require("obelus.approve")._forbidden
  local out = {}
  for _, cp in ipairs(vim.fn.str2list((s:gsub("%z", " ")), true)) do
    if cp < 0x20 or (cp >= 0x7F and cp <= 0x9F) or cp == 0x2028 or cp == 0x2029 then
      out[#out + 1] = 0x20
    elseif not forbidden(cp) then
      out[#out + 1] = cp
    end
  end
  return vim.trim((vim.fn.list2str(out, true):gsub("%s+", " ")))
end

-- a field of at most M._META.field_chars characters, "…" when cut; nil if not a
-- non-blank string. A huge value is first cut to M._META.field_bytes at a
-- character boundary (never inside a code point), then neutralized, then cut on
-- characters; any cut shows "…".
local function field(v)
  if type(v) ~= "string" then
    return nil
  end
  local max, cut = M._META.field_chars, false
  if #v > M._META.field_bytes then
    local k = M._META.field_bytes
    for _ = 1, 3 do -- back off over at most 3 continuation bytes of the next code point
      local nb = v:byte(k + 1)
      if not (nb and nb >= 0x80 and nb < 0xC0) then
        break
      end
      k = k - 1
    end
    v, cut = v:sub(1, k), true
  end
  local s = neutral(v)
  if s == "" then
    return nil
  end
  if cut or vim.fn.strchars(s) > max then
    if vim.fn.strchars(s) >= max then
      s = vim.fn.strcharpart(s, 0, max - 1)
    end
    s = s .. "…"
  end
  return s
end

-- the line a tool event shows, worded as in Luodda's chat
local function tool_line(op, url)
  if op == "search" then
    return "> searched the web" .. (url and (": " .. url) or "")
  elseif op == "fetch" and url then
    return "> fetched: " .. url
  elseif op == "open" and url then
    return "> opened: " .. url
  end
  return "> used a tool: " .. op .. (url and (" " .. url) or "")
end

local function meta_for(st)
  local m = meta[st.id]
  if not (m and m.st == st) then
    m = { st = st, b = st.b, turn_id = st.turn_id, rows = {} }
    meta[st.id] = m
  end
  return m
end

-- one display-only event of a send that still owns its record
local function on_turn_event(st, ev)
  if ev.type == "thinking" then
    if type(ev.text) ~= "string" or st.acc ~= "" then
      return -- not text, or the answer started: thinking shows only before it
    end
    local max = M._META.thinking_bytes
    local old = meta[st.id]
    old = old and old.st == st and old.thinking
    if not old and neutral(ev.text:sub(-max)) == "" then
      return -- blank or format-only thinking: no entry, no empty row
    end
    local m = meta_for(st)
    local s = (m.thinking or "") .. ev.text
    if #s > max then
      s = s:sub(-max):gsub("^[\128-\191]+", "") -- the latest bytes, from a whole character
      m.cut = true
    end
    m.thinking = s
  elseif ev.type == "tool" or ev.type == "notice" then
    local text
    if ev.type == "tool" then
      local op = field(ev.operation)
      local url = field(ev.url)
      if not op or (ev.url ~= nil and not url) then
        return -- no operation, or a url that is not text
      end
      text = tool_line(op, url)
    else
      local s = field(ev.text)
      if not s then
        return
      end
      text = "> " .. s
    end
    local m = meta_for(st)
    if #m.rows < M._META.rows then
      m.rows[#m.rows + 1] = { text = text, above = st.acc == "" }
    end
  end
end

-- Where a record's rows belong now: the agent turn right after the user turn
-- with the rows' turn_id (a reply, live or done), or `true` for a failed turn
-- whose user turn is still the last one. nil = their turn is gone.
local function anchor(m, c)
  local turns = require("obelus.store").turns(c)
  for i, t in ipairs(turns) do
    if t.author == "you" and t.turn_id ~= nil and t.turn_id == m.turn_id then
      if m.failed then
        return i == #turns or nil
      end
      local reply = turns[i + 1]
      return reply and reply.author == "agent" and reply or nil
    end
  end
end

---The display-only rows of a backend thread, for thread.build: nil, or
---{ turn?, failed?, rows = { { text, above } }, thinking?, cut?, error? }:
---`turn` is the agent turn they show with; `failed` puts them in their own block
---after the turns. A COPY: callers cannot reach the state. Rows whose turn is
---gone are dropped here (never moved to another turn).
---@param c table a record
function M._meta_of(c)
  local m = type(c) == "table" and c.backend and meta[c.id]
  if not (m and m.b.name == c.backend and backends[c.backend] == m.b) then
    return nil
  end
  local at = anchor(m, c)
  if not at then
    if m.st.done then
      meta[c.id] = nil
    end
    return nil
  end
  local thinking = not m.st.done and m.st.acc == "" and m.thinking ~= nil and neutral(m.thinking) or nil
  return {
    turn = at ~= true and at or nil,
    failed = m.failed,
    rows = vim.deepcopy(m.rows),
    thinking = thinking ~= "" and thinking or nil,
    cut = m.cut,
    error = m.error,
  }
end

-- drop the rows of `b`'s records that are gone or whose turn is gone
local function prune_meta(b)
  local store = require("obelus.store")
  for id, m in pairs(meta) do
    if m.b == b and m.st.done then
      local c = store.get(id)
      if c then
        M._meta_of(c)
      else
        meta[id] = nil
      end
    end
  end
end

-- ── sends ─────────────────────────────────────────────────────────────────────

-- Does this send still own its record AND its job (same registration, same
-- record table, same job registration)? Anything else is a stale callback.
local function owns(st)
  return not st.done
    and backends[st.b.name] == st.b
    and inflight[st.id] == st
    and require("obelus.store").get(st.id) == st.c
    and require("obelus.jobs").get(st.id) == st.spec
end

-- The ONE terminal transition of a send (idempotent): "done", "error",
-- "cancel" (the user cancelled; review.cancel tidies the record) or
-- "invalidate" (its registration or record went away).
-- Call the backend's cancel function exactly once, with the stored reason, and
-- only after a cancel or an invalidation — never after "done" or "error".
local function fire_cancel(st)
  if st.cancel_info and st.cancel and not st.cancel_fired then
    st.cancel_fired = true
    pcall(st.cancel, st.cancel_info)
  end
end

local function settle(st, kind, text, cancel_reason)
  if st.done then
    return
  end
  local own = owns(st)
  st.done = true
  local store, jobs, progress = require("obelus.store"), require("obelus.jobs"), require("obelus.progress")
  if inflight[st.id] == st then
    inflight[st.id] = nil
  end
  if jobs.get(st.id) == st.spec then
    jobs.clear(st.id)
  end
  -- the backend's cancel is EXTERNAL code (it may re-enter the API): it runs
  -- last, after every change below, so nothing here acts on a stale `own`
  -- the backend learns why: only an explicit user cancel is "user"; every
  -- internal path (reload, DirChanged, replace, unregister, delete, clear) is
  -- "invalidate" — obelus detaches and ignores late events either way. The
  -- reason is KEPT on the send: if this runs inside send() (before it returned
  -- its cancel function), the call happens once that function arrives.
  if kind == "cancel" or kind == "invalidate" then
    local reason = { reason = (kind == "cancel" and cancel_reason == "user") and "user" or "invalidate" }
    st.cancel_info = reason
  end
  if not own then
    pcall(progress.finish, st.job, false, "")
    fire_cancel(st)
    return -- stale: touch nothing that a newer registration/record owns
  end
  -- the display-only rows: thinking ends with the turn (it shows only while
  -- waiting); tool and notice lines stay with the reply, or with the error,
  -- until the next send; a cancelled or invalidated turn keeps none
  local m = meta[st.id]
  if m and m.st == st then
    m.thinking = nil
    if kind == "error" then
      m.failed = true -- the streamed turn is dropped below: the rows stay under the message
      m.error = st.b.turn_events and st.err_msg or nil
    end
    if (kind ~= "done" and kind ~= "error") or (#m.rows == 0 and not m.error) then
      meta[st.id] = nil
    end
  elseif kind == "error" and st.b.turn_events and st.err_msg then
    meta[st.id] = { st = st, b = st.b, turn_id = st.turn_id, rows = {}, failed = true, error = st.err_msg }
  end
  if kind == "done" then
    store.stream_finish(st.id, text, nil, true)
    if st.draft then
      st.draft.committed = true -- handed to and answered by the backend: now history
    end
    if st.turn then
      st.turn.committed = true
    end
    pcall(progress.finish, st.job, true, text)
    require("obelus.review").refresh()
  elseif kind == "error" then
    -- like the CLI's failure path: drop the partial preview so nothing the backend
    -- streamed stays in the thread as if it were a reply; the message is a draft again
    store.stream_discard(st.id)
    store.clear_dispatching(st.id)
    pcall(progress.finish, st.job, false, "")
    require("obelus.review").refresh()
    local m_err = meta[st.id] and meta[st.id].st == st and meta[st.id].error
    notify_failure(
      st.b.name,
      m_err and ("could not answer (" .. m_err .. ") — your message is back in the draft")
        or "could not answer — your message is back in the draft"
    )
  elseif kind == "invalidate" then
    store.abort(st.id)
    pcall(progress.finish, st.job, false, "")
  end
  fire_cancel(st)
end

-- cancel and invalidate every send matching `pred`
local function invalidate_sends(pred)
  local victims = {}
  for _, st in pairs(inflight) do
    if pred(st) then
      victims[#victims + 1] = st
    end
  end
  for _, st in ipairs(victims) do
    settle(st, "invalidate")
  end
end

-- Stream one turn through the backend's transport, with the same store/progress
-- choreography as transport/cli.lua's run_stream. The request carries only the
-- thread id and the new text: the backend owns the history and its replay.
local function run_turn(c, b)
  local store, jobs = require("obelus.store"), require("obelus.jobs")
  local draft = draft_of(c)
  local tail = c.turns and c.turns[#c.turns]
  local turn_id, text
  if draft then
    -- one stable id per submitted text: a retry of the same draft reuses it,
    -- an edited draft is a new message with a new id
    if not (draft.turn_id and draft._api_sent_text == draft.text) then
      draft.turn_id = M._new_turn_id()
    end
    draft._api_sent_text = draft.text
    turn_id, text = draft.turn_id, draft.text
  elseif tail and tail.author == "you" and tail.turn_id then
    turn_id, text = tail.turn_id, tail.text -- stored, unanswered: the backend only answers it
  elseif tail and tail.author == "you" then
    vim.notify(
      "obelus: the " .. b.name .. " backend gave this message no turn id — it cannot be retried safely",
      vim.log.levels.WARN
    )
    return false
  else
    vim.notify("obelus: nothing to send on this thread — reply first", vim.log.levels.WARN)
    return false
  end
  local id = c.id
  meta[id] = nil -- a new send: the last reply's display-only rows go
  store.stream_start(id)
  local st = { b = b, c = c, id = id, draft = draft, turn = c._stream_turn, turn_id = turn_id, done = false, acc = "" }
  st.spec = {
    transport = "api:" .. b.name,
    cancel = function(reason) -- jobs.cancel(id, "user") from an explicit cancel
      settle(st, "cancel", nil, reason)
    end,
  }
  inflight[id] = st
  jobs.register(id, st.spec)
  st.job = require("obelus.progress").start({ label = b.label, comments = { c } })
  local function handle(ev)
    if type(ev) ~= "table" or not owns(st) then
      if not st.done and not owns(st) then
        settle(st, "invalidate") -- a late callback found its record/job replaced
      end
      return
    end
    if ev.type == "delta" then
      if type(ev.text) == "string" then
        st.acc = st.acc .. ev.text
        store.stream_update(id, st.acc)
      end
    elseif ev.type == "done" then
      local final = type(ev.text) == "string" and ev.text or st.acc
      settle(st, final:match("^%s*$") and "error" or "done", final)
    elseif ev.type == "error" then
      if b.turn_events then
        st.err_msg = field(ev.message)
      end
      settle(st, "error")
    elseif b.turn_events and (ev.type == "thinking" or ev.type == "tool" or ev.type == "notice") then
      on_turn_event(st, ev)
    end
  end
  local function emit(ev)
    if vim.in_fast_event() then
      vim.schedule(function()
        handle(ev)
      end)
    else
      handle(ev)
    end
  end
  local ok, cancel = pcall(b.transport.send, { id = c.backend_id, turn_id = turn_id, text = text }, emit)
  if type(cancel) == "function" then
    st.cancel = cancel
    fire_cancel(st) -- cancelled/invalidated while send() ran: now, with its reason
  end
  if not ok then
    settle(st, "error") -- a no-op when send() already finished (done, then threw)
  end
  return true
end

-- ── refresh / registration ────────────────────────────────────────────────────

---Re-read a backend buffer's threads from its store and repaint. Called
---automatically when a matched buffer is first shown (and after a store
---reload); call it yourself after the backend's data changed elsewhere.
---Threads with a reply in flight keep their state, and a local unsent draft
---survives.
---@param bufnr? integer
---@return boolean ok
function M.refresh(bufnr)
  bufnr = (bufnr == nil or bufnr == 0) and vim.api.nvim_get_current_buf() or bufnr
  local name, b = owner_of(bufnr)
  local file = name and abspath(bufnr)
  if not (name and file) then
    return false
  end
  local ok, list = pcall(b.store.list, bufnr)
  -- list() is external: if it replaced or removed this registration, or the
  -- buffer went away or was renamed, this result is stale (the newer
  -- registration refreshed itself)
  if backends[name] ~= b or not vim.api.nvim_buf_is_valid(bufnr) or abspath(bufnr) ~= file then
    return false
  end
  if not ok or type(list) ~= "table" then
    notify_failure(name, "could not list its threads")
    return false
  end
  synced[bufnr] = b.gen
  local store = require("obelus.store")
  local keep, live, drafts = {}, {}, {}
  for _, c in ipairs(store.comments) do
    local mine = c.backend == name and c.file == file
    if mine and owner(c) and inflight[c.id] and inflight[c.id].c == c then
      keep[#keep + 1] = c -- a reply in flight: keep its live record
      live[c.id] = true
    elseif mine then
      local d = owner(c) and draft_of(c)
      drafts[c.id] = d or nil
    else
      keep[#keep + 1] = c
    end
  end
  for _, t in ipairs(list) do
    local rec = to_record(b, bufnr, file, t)
    if rec and not live[rec.id] then
      local d = drafts[rec.id]
      local stored = false
      -- only the unchanged, submitted version of a draft can be the stored turn
      -- (matched by id, never by text); an edited draft stays a draft
      local submitted = d and d.turn_id and d._api_sent_text == d.text
      for _, t in ipairs(submitted and rec.turns or {}) do
        stored = stored or (t.author == "you" and t.turn_id == d.turn_id) -- reconciled by id, never by text
      end
      if d and not stored then
        rec.turns[#rec.turns + 1] =
          { author = "you", text = d.text, turn_id = d.turn_id, _api_sent_text = d._api_sent_text }
      end
      keep[#keep + 1] = rec
      live[rec.id] = true
    end
  end
  for i = #store.comments, 1, -1 do
    store.comments[i] = nil
  end
  for i, c in ipairs(keep) do
    store.comments[i] = c
  end
  prune_meta(b) -- rows whose thread or turn this listing no longer has
  pcall(require("obelus.render").render_all)
  return true
end

local function refresh_loaded(name, b)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if backends[name] ~= b then
      return -- replaced while refreshing (re-entered): the newer one refreshes itself
    end
    if vim.api.nvim_buf_is_loaded(buf) and M.backend_for(buf) == name then
      M.refresh(buf)
    end
  end
end

local function ensure_autocmds()
  if augroup then
    return
  end
  augroup = vim.api.nvim_create_augroup("obelus_api", { clear = true })
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = augroup,
    callback = function(ev)
      local name, b = owner_of(ev.buf)
      if name and synced[ev.buf] ~= b.gen then
        M.refresh(ev.buf)
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = augroup,
    callback = function(ev)
      synced[ev.buf] = nil
    end,
  })
end

-- End an OLD registration that the caller has already taken out of the
-- registry (replaced or removed): drop only that generation's mirrors and sync
-- marks, then cancel and invalidate its sends. The external cancels run last,
-- so a nested registration they make is never touched by this.
local function detach(name, old)
  local store = require("obelus.store")
  if package.loaded["obelus.chatview"] then
    package.loaded["obelus.chatview"]._on_detach(name) -- its views close: on_close(h, "backend")
  end
  for i = #store.comments, 1, -1 do
    local c = store.comments[i]
    if c.backend == name and c._api_gen == old.gen then
      table.remove(store.comments, i)
    end
  end
  for buf, g in pairs(synced) do
    if g == old.gen then
      synced[buf] = nil
    end
  end
  invalidate_sends(function(st)
    return st.b == old
  end)
  for id, m in pairs(meta) do
    if m.b == old then
      meta[id] = nil
    end
  end
  for id, c in pairs(chats) do
    if c.backend == name and c._api_gen == old.gen then
      chats[id] = nil
    end
  end
end

---Register a backend. Registering a name again REPLACES it: the old
---registration's sends are cancelled and its late callbacks ignored. Errors
---on a malformed spec.
---@param spec obelus.api.Backend
function M.register_backend(spec)
  local function need(cond, what)
    if not cond then
      error("obelus.api.register_backend: " .. what, 3)
    end
  end
  need(type(spec) == "table", "spec must be a table")
  need(type(spec.name) == "string" and spec.name:match("^[%w_-]+$") ~= nil, "name must match [%w_-]+")
  need(type(spec.match) == "function", "match must be a function")
  need(type(spec.store) == "table", "store must be a table")
  for _, fn in ipairs({ "list", "create", "update", "delete", "resolve" }) do
    need(type(spec.store[fn]) == "function", "store." .. fn .. " must be a function")
  end
  need(type(spec.transport) == "table" and type(spec.transport.send) == "function", "transport.send must be a function")
  need(type(spec.schemes) == "table" and #spec.schemes > 0, "schemes must be a non-empty list")
  need(spec.turn_events == nil or type(spec.turn_events) == "boolean", "turn_events must be a boolean")
  need(spec.store.get_chat == nil or type(spec.store.get_chat) == "function", "store.get_chat must be a function")
  for _, s in ipairs(spec.schemes) do
    need(require("obelus.claims").valid(s), "invalid scheme " .. vim.inspect(s) .. " (lowercase, [a-z][a-z0-9+.-]*)")
  end
  require("obelus.claims").claim(spec.schemes)
  local old = backends[spec.name]
  local b = {
    name = spec.name,
    gen = next_gen(),
    match = spec.match,
    store = spec.store,
    transport = spec.transport,
    label = type(spec.label) == "string" and spec.label or spec.name,
    turn_events = spec.turn_events == true or nil,
  }
  if not old then
    order[#order + 1] = spec.name
  end
  backends[spec.name] = b -- the new one owns the name before any old code runs
  ensure_autocmds()
  if old then
    detach(spec.name, old) -- replacement: the old generation's work ends here
  end
  -- a cancel above may have registered this name AGAIN (re-entry): the latest
  -- registration wins and refreshes itself; this one stops here
  if backends[spec.name] == b then
    refresh_loaded(spec.name, b)
  end
  pcall(require("obelus.render").render_all)
  return true
end

---Remove a backend: cancel its sends, drop its mirrored threads from obelus's
---memory (its data stays in the backend).
---@param name string
function M.unregister_backend(name)
  local old = backends[name]
  if not old then
    return false
  end
  backends[name] = nil -- detached first: its external cancels may re-register the name
  for i = #order, 1, -1 do
    if order[i] == name then
      table.remove(order, i)
    end
  end
  detach(name, old)
  pcall(require("obelus.render").render_all)
  return true
end

---Claim URI schemes (lowercase, e.g. { "luodda" }) before a backend registers —
---call it from your plugin/ file. Records on those schemes never reach obelus's
---own agents again, across restarts (see :h obelus-quarantine). Errors on an
---invalid name; returns whether the claim was saved to disk.
---@param schemes string[]
---@return boolean saved
function M.claim_schemes(schemes)
  return require("obelus.claims").claim(schemes)
end

---Schemes claimed so far (on disk and in this session), sorted.
---@return string[]
function M.claimed_schemes()
  return require("obelus.claims").list()
end

---Names of the registered backends, in match order.
---@return string[]
function M.backends()
  return vim.deepcopy(order)
end

-- ── chat views (api.open_chat; the view is obelus.chatview) ────────────────────
-- A backend chat is mirrored as a STANDALONE record: id "api:<backend>:chat:<id>",
-- a pseudo file "obelus-chat://<backend>/<id>" no buffer has, no range. It is
-- kept HERE, never in store.comments: store.get finds it (so chat_send, the
-- send path above and the turn events work unchanged), but no list, count,
-- batch, mention, band, quickfix or save ever walks it. It lives until its
-- backend is replaced or unregistered: draft, a reply in flight and the
-- display-only rows survive a closed view and a store reload.

---@class obelus.api.ChatKey
---@field [1] string lhs, e.g. ",a"
---@field [2] fun(h: obelus.api.ChatHandle)
---@field desc string shown in the reply box's hint footer when hints are on
---@field mode? string|string[] default "n"

---@class obelus.api.ChatOpts
---@field backend string a registered backend whose store has get_chat
---@field id string|integer the chat id
---@field win integer the window the view takes (the caller made it: split, vsplit or float)
---@field name? string history buffer name; the reply box gets name .. " · reply"
---@field title? string winbar of a split, title of a bordered float
---@field header? string[] dim lines above the turns
---@field agent_name? string the agent turn header
---@field keys? obelus.api.ChatKey[] buffer-local keys on the history and the reply box
---@field focus? "input"|"history"|false default "input"
---@field look? "bubbles"|"plain" default "bubbles"; keys.chat.look switches it
---@field box_rows? { min?: integer, max?: integer, history?: integer } the reply box's rows (default 3, 10, 0)
---@field on_close? fun(h: obelus.api.ChatHandle, reason: "user"|"window"|"backend"|"replaced")

---@class obelus.api.ChatHandle
---@field valid fun(): boolean
---@field win fun(): integer|nil
---@field bufs fun(): { history: integer, input: integer|nil }
---@field focus fun(where?: "input"|"history")
---@field refresh fun(): boolean re-read get_chat and repaint; a reply in flight and the draft stay
---@field set_header fun(lines: string[])
---@field set_draft fun(text: string) put text in the reply box (not sent)
---@field send fun(text?: string): boolean send the draft, or `text`, exactly like <CR>
---@field close fun()

local function chat_id(name, bid)
  return "api:" .. name .. ":chat:" .. bid
end

-- A backend chat as a standalone record (nil if malformed). As to_record: every
-- reported turn is committed; an empty conversation is allowed.
local function to_chat(b, bid, chat)
  if type(chat) ~= "table" then
    return nil
  end
  local turns, agent_last = {}, nil
  for _, turn in ipairs(type(chat.turns) == "table" and chat.turns or {}) do
    if type(turn) == "table" and (turn.author == "you" or turn.author == "agent") and type(turn.text) == "string" then
      turns[#turns + 1] = {
        author = turn.author,
        text = turn.text,
        committed = true,
        turn_id = type(turn.turn_id) == "string" and turn.turn_id ~= "" and turn.turn_id or nil,
      }
      if turn.author == "agent" then
        agent_last = turn.text
      end
    end
  end
  return {
    id = chat_id(b.name, bid),
    standalone = true,
    backend = b.name,
    backend_id = bid,
    file = "obelus-chat://" .. b.name .. "/" .. bid,
    range = { sl = 1, el = 1 },
    kind = "line",
    selected_text = {},
    comment = "", -- never a synthesized first turn (store.turns): the turns are the chat
    turns = turns,
    last_result = agent_last,
    status = "open",
    closed = field(chat.closed),
    created_at = os.time(),
    _api_status = "open",
    _api_gen = b.gen,
  }
end

-- store.get's fallback: the chat record with this id, or nil
function M._chat(id)
  return chats[id]
end

-- Read a chat from its backend (get_chat) into its record: the record with a
-- reply in flight is kept (only `closed` follows); otherwise a fresh record
-- replaces it, keeping the unsent draft unless the backend now stores that
-- turn (matched by turn_id, never by text — as M.refresh). nil, reason on failure.
local function sync_chat(b, bid)
  local ok, chat = pcall(b.store.get_chat, bid)
  if backends[b.name] ~= b then
    return nil, "the " .. b.name .. " backend changed while reading the chat"
  end
  if not ok then
    return nil, "the " .. b.name .. " backend could not read the chat"
  end
  if chat == nil then
    return nil, "the " .. b.name .. " backend has no chat " .. bid
  end
  local rec = to_chat(b, bid, chat)
  if not rec then
    return nil, "the " .. b.name .. " backend gave a malformed chat"
  end
  local old = chats[rec.id]
  if old and owner(old) == b and inflight[rec.id] and inflight[rec.id].c == old then
    old.closed = rec.closed
    return old
  end
  local d = old and owner(old) and draft_of(old)
  if d and d.text ~= "" then
    local submitted = d.turn_id and d._api_sent_text == d.text
    local stored = false
    for _, t in ipairs(submitted and rec.turns or {}) do
      stored = stored or (t.author == "you" and t.turn_id == d.turn_id)
    end
    if not stored then
      rec.turns[#rec.turns + 1] =
        { author = "you", text = d.text, turn_id = d.turn_id, _api_sent_text = d._api_sent_text }
    end
  end
  chats[rec.id] = rec
  return rec
end

---Re-read an open chat's record from its backend (obelus.chatview's refresh).
---@param id string the record id
---@return table|nil record, string? reason
function M._sync_chat(id)
  local c = chats[id]
  local b = owner(c)
  if not b then
    return nil, "its backend is gone"
  end
  return sync_chat(b, c.backend_id)
end

---Open a backend's chat in the caller's window `opts.win`. See :h obelus-api-chat.
---@param opts obelus.api.ChatOpts
---@return obelus.api.ChatHandle|nil handle, string? reason
function M.open_chat(opts)
  if type(opts) ~= "table" then
    return nil, "open_chat: opts must be a table"
  end
  local b = type(opts.backend) == "string" and backends[opts.backend] or nil
  if not b then
    return nil, "open_chat: no backend named " .. tostring(opts.backend) .. " is registered"
  end
  if type(b.store.get_chat) ~= "function" then
    return nil, "open_chat: the " .. b.name .. " backend has no store.get_chat"
  end
  if type(opts.id) ~= "string" and type(opts.id) ~= "number" then
    return nil, "open_chat: id must be a string or a number"
  end
  if type(opts.win) ~= "number" or not vim.api.nvim_win_is_valid(opts.win) then
    return nil, "open_chat: win must be a valid window"
  end
  for _, k in ipairs({ "name", "title", "agent_name" }) do
    if opts[k] ~= nil and type(opts[k]) ~= "string" then
      return nil, "open_chat: " .. k .. " must be a string"
    end
  end
  if opts.header ~= nil and type(opts.header) ~= "table" then
    return nil, "open_chat: header must be a list of strings"
  end
  if opts.on_close ~= nil and type(opts.on_close) ~= "function" then
    return nil, "open_chat: on_close must be a function"
  end
  for _, k in ipairs(type(opts.keys) == "table" and opts.keys or {}) do
    if type(k) ~= "table" or type(k[1]) ~= "string" or type(k[2]) ~= "function" then
      return nil, "open_chat: each key must be { lhs, fn, desc = … }"
    end
  end
  if opts.keys ~= nil and type(opts.keys) ~= "table" then
    return nil, "open_chat: keys must be a list"
  end
  if opts.look ~= nil and opts.look ~= "bubbles" and opts.look ~= "plain" then
    return nil, 'open_chat: look must be "bubbles" or "plain"'
  end
  if opts.box_rows ~= nil then
    if type(opts.box_rows) ~= "table" then
      return nil, "open_chat: box_rows must be a table { min?, max?, history? }"
    end
    for _, k in ipairs({ "min", "max", "history" }) do
      local n, least = opts.box_rows[k], k == "history" and 0 or 1
      if n ~= nil and (type(n) ~= "number" or n % 1 ~= 0 or n < least or n > 1000) then
        return nil, ("open_chat: box_rows.%s must be a whole number from %d to 1000"):format(k, least)
      end
    end
    local r = vim.tbl_extend("force", require("obelus.chatview").LOOK.box_rows, opts.box_rows)
    if r.max < r.min then
      return nil, ("open_chat: box_rows.max (%d) is under box_rows.min (%d)"):format(r.max, r.min)
    end
  end
  local bid = tostring(opts.id)
  local c = chats[chat_id(b.name, bid)]
  if not (c and owner(c) == b) then -- a chat already in memory reopens as it is
    local why
    c, why = sync_chat(b, bid)
    if not c then
      return nil, "open_chat: " .. why
    end
  end
  return require("obelus.chatview").open(c.id, opts)
end

-- ── store hooks (called from obelus.store) ────────────────────────────────────

-- store.load, after the JSONL replaced the in-memory list: every mirror and its
-- record identity is gone, so end all sends and list visible backend buffers again.
function M._on_reload()
  if not M._active() then
    return
  end
  invalidate_sends(function()
    return true
  end)
  meta = {}
  synced = {}
  for _, name in ipairs(vim.deepcopy(order)) do
    if backends[name] then
      refresh_loaded(name, backends[name])
    end
  end
  if package.loaded["obelus.chatview"] then
    package.loaded["obelus.chatview"]._on_reload() -- open chat views read get_chat again
  end
end

-- store.add, before the record is inserted. Returns false to refuse: a new
-- comment on a backend buffer exists only once the backend stored it.
function M._adopt(c)
  if c.backend ~= nil or not M._active() then
    return true
  end
  local bufnr = buf_for_file(c.file)
  if not bufnr then
    return true
  end
  local name, b, stale = owner_of(bufnr)
  if stale and not name then
    -- a match() changed its registration while deciding: fail closed, retry
    notify_failure("matching", "changed while saving this comment — try again")
    return false
  end
  if not name then
    return true
  end
  -- a retry of a refused create with unchanged text carries that attempt's id
  -- (capture keeps it), so an idempotent backend can join the two attempts
  local first_turn_id = c._api_turn_id or M._new_turn_id()
  c._api_turn_id = first_turn_id -- the caller can offer it to the retry
  local ok, t = pcall(b.store.create, bufnr, {
    range = vim.deepcopy(c.range),
    kind = c.kind,
    text = c.comment,
    turn_id = first_turn_id,
    selected_text = vim.deepcopy(c.selected_text or {}),
    ask = c.ask,
  })
  if not (ok and type(t) == "table" and (type(t.id) == "string" or type(t.id) == "number")) then
    notify_failure(name, "could not save this comment")
    return false
  end
  -- create() is external: its result belongs to registration `b` only. If `b`
  -- was replaced or removed meanwhile (or the buffer changed), the result is
  -- stale: it is never relabelled for a newer registration and never used to
  -- remove that one's mirrors. Refuse; the current registration lists its own
  -- store, and the composer keeps this attempt's turn id for a retry.
  if backends[name] ~= b or not vim.api.nvim_buf_is_valid(bufnr) or abspath(bufnr) ~= c.file then
    notify_failure(name, "changed while saving this comment — try again")
    return false
  end
  local store = require("obelus.store")
  local id = mirror_id(name, tostring(t.id))
  for i = #store.comments, 1, -1 do -- a nested refresh of THIS registration may already list it
    local x = store.comments[i]
    if x.id == id and x._api_gen == b.gen and not inflight[id] then
      table.remove(store.comments, i)
    end
  end
  c.backend = name
  c.backend_id = tostring(t.id)
  c.id = mirror_id(name, c.backend_id)
  c.tag = nil -- backend threads never join a tag or a batch
  c.scratch = nil -- their lifetime is the backend's, not ask-mode scratch
  c.turns = { { author = "you", text = c.comment, committed = true, turn_id = first_turn_id } }
  c._api_status = c.status
  c._api_gen = b.gen
  return true
end

-- store.update, BEFORE the fields are applied. Returns false to refuse (the
-- backend failed or is gone): the mirror then stays as the backend has it.
function M._on_update(c, fields)
  local persisted = fields.comment ~= nil or fields.status ~= nil
  local b = owner(c)
  if not b then
    if persisted then
      notify_failure(c.backend, "is not available — nothing was changed")
    end
    return not persisted
  end
  -- update()/resolve() are external: afterwards this record must still be the
  -- live mirror of the same registration, or the change is not applied here
  local function still_mine()
    return owner(c) == b and require("obelus.store").get(c.id) == c
  end
  if type(fields.comment) == "string" and fields.comment ~= c.comment then
    if not pcall(b.store.update, c.backend_id, { text = fields.comment }) then
      notify_failure(b.name, "could not save the edit")
      return false
    end
    if not still_mine() then
      return false
    end
    if c.turns and c.turns[1] then
      c.turns[1].text = fields.comment -- the backend took the edit: history follows
    end
  end
  if fields.status ~= nil then
    local resolved = fields.status == "resolved"
    if resolved ~= (c._api_status == "resolved") then
      if not pcall(b.store.resolve, c.backend_id, resolved) then
        notify_failure(b.name, resolved and "could not resolve the thread" or "could not reopen the thread")
        return false
      end
      if not still_mine() then
        return false
      end
      c._api_status = fields.status -- acknowledged only now
    end
  end
  return true
end

-- store.remove, BEFORE the record is dropped. Returns false to refuse.
function M._on_remove(c)
  local b = owner(c)
  if not b then
    notify_failure(c.backend, "is not available — nothing was deleted")
    return false
  end
  if not pcall(b.store.delete, c.backend_id) then
    notify_failure(b.name, "could not delete the thread")
    return false
  end
  -- delete() is external; store.remove re-finds the record by identity after
  -- this returns, so a re-entrant refresh cannot make it drop another record
  invalidate_sends(function(st)
    return st.c == c
  end)
  meta[c.id] = nil -- by id: whatever record table now carries it
  return true
end

-- ── transport hook (called from obelus.transport) ─────────────────────────────

-- transport.submit, first thing: nil = no backend thread involved (obelus's own
-- eligibility gate follows); true = sent through the backend; false = refused.
function M._route_submit(opts)
  local comments = opts.comments or require("obelus.store").pending()
  local mine = false
  for _, list in ipairs({ comments, opts.actions_comments or {} }) do
    for _, c in ipairs(list) do
      mine = mine or (type(c) == "table" and c.backend ~= nil)
    end
  end
  if not mine then
    return nil
  end
  local c = comments[1]
  local b = #comments == 1 and not opts.actions_comments and not opts.batch and c.backend and owner(c)
  if not b then
    vim.notify("obelus: not sent — threads of an extension backend only go to that backend", vim.log.levels.ERROR)
    return false
  end
  return run_turn(c, b)
end

-- ── approve ───────────────────────────────────────────────────────────────────

---Show a keyboard-driven Approve/Deny prompt. See :h obelus-api-approve.
---@param opts obelus.ApproveOpts
---@return { cancel: fun() }
function M.approve(opts)
  return require("obelus.approve").approve(opts)
end

---Focus the pending approval prompt (what :ObelusApprove does).
---@return boolean focused
function M.approve_focus()
  return require("obelus.approve").focus()
end

return M
