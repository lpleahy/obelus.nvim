local M = {}

-- zindex bands, lowest → highest. Every obelus float takes one of these instead of
-- a scattered literal, so stacking is a single policy: a newly opened window lands
-- on top of everything in the bands below it (newest wins within a band — Neovim
-- stacks same-zindex floats by recency). PREVIEW deliberately sits UNDER the chat
-- + input; OVERLAY is any take-over surface (:ObelusPrompt, :ObelusJobs, the
-- review browser, the comment prompt) that must beat the input's band.
M.z = { PREVIEW = 40, CHAT = 50, INPUT = 60, OVERLAY = 70, STATUS = 200 }

---@class obelus.Config
---@field render obelus.Config.Render
M.defaults = {
  -- Surrounding lines captured with each comment (no git/diff dependency).
  context = { before = 3, after = 3 },

  -- Ask mode (<prefix>i / :ObelusAsk): a one-key question about the line or
  -- selection under the cursor — captured, framed as a QUESTION (not review
  -- feedback) and dispatched immediately as a streamed, read-only reply. See
  -- |obelus-ask|.
  ask = {
    -- which transport.cli.models slot answers: "fast" | "send" | "batch", or a
    -- literal model id passed verbatim
    model = "fast",
    -- what surrounds the asked lines in the prompt: "function" = the enclosing
    -- function/method via treesitter (falls back to `lines` when there is no
    -- parser or no enclosing function); "lines" = `lines` each side; an integer
    -- = that many lines each side
    context = "function",
    lines = 20,
    -- hard cap on context lines sent; a bigger enclosing function is trimmed to
    -- a window of this size around the asked lines
    max_lines = 120,
    -- flag ask threads scratch: never swept into a batch submit / dispatch-all /
    -- tag / project briefing, cleared together by <prefix>I / :ObelusAskClear.
    -- false = an ask thread is an ordinary review thread once answered.
    scratch = true,
  },

  -- Engagement modality (one or the other — toggle with :ObelusMode):
  --   "inline"  — chat in the file via bands; the sidebar is a navigator
  --   "sidebar" — chat lives in the threads sidebar
  mode = "inline",

  persist = {
    backend = "data", -- "data" (out-of-repo, keyed by project) | "jsonl" (in-repo file)
    path = ".ai/review.jsonl", -- used when backend == "jsonl"
    auto = true, -- save on every mutation, load on setup
  },

  -- Project key: the nearest ancestor with a project marker (.git / .hg / .svn), so
  -- threads are scoped per-project regardless of where you cd; falls back to the cwd.
  root = function()
    local start = vim.fn.getcwd()
    local found = vim.fs.find({ ".git", ".hg", ".svn" }, { upward = true, path = start })[1]
    if found then
      return vim.fn.fnamemodify(found, ":h")
    end
    return start
  end,

  view = { default = "buffer" }, -- "buffer" | "quickfix" | "split"

  render = {
    enabled = true,
    -- In-file gutter/eol decorations for a comment's range.
    annotations = {
      signs = true, -- gutter sign on every line of the range
      sign = "▌", -- the gutter sign glyph
      sign_hl = "DiagnosticInfo", -- gutter sign highlight group
      ask_sign = "?", -- gutter sign for an ask thread (|obelus-ask|)
      ask_sign_hl = "DiagnosticHint", -- its highlight group
      preview = true, -- eol first-line preview text (inline mode, bands off only)
      preview_hl = "Comment", -- eol preview highlight group
      preview_prefix = "  ▌ ", -- eol preview glyph/prefix
      resolved_sign = "✓", -- gutter sign for a hidden resolved comment
      show_resolved = false, -- hide resolved threads (just the gutter sign); <leader>oh toggles
    },
    winblend = 0, -- 0 = opaque floats; >0 (e.g. 12) = see-through popup/input/compose
    -- the plain look: drop bubble backgrounds (NONE) everywhere; keep bars/dividers/text.
    -- Toggle live for the session with <prefix>O / :ObelusTransparent [on|off|toggle].
    transparent = false,
    bar = "▎", -- left accent bar glyph (1 cell); e.g. "▌" or "█" for a thicker/bolder bar
    -- Keybind hint footers in the chat surfaces (the sidebar/popup keybind line, the
    -- docked reply box's footer, and the quick-reply composer's footer) — ONE switch
    -- for all of them. Off = cleaner (the keys still work). Toggle live with
    -- <prefix>? / :ObelusHints / obelus.toggle_hints().
    hints = false,
    -- THE one popup-geometry knob. false (default): the original adaptive
    -- behavior — every pass re-picks the roomier side of the selection, and each
    -- surface sizes its own comfortable width. true: the hover preview and the
    -- chat popup share ONE geometry — the chat's width recipe (auto base +
    -- grow-to-content) and a per-thread anchor side decided on first placement
    -- and HELD — so replying to a hovered thread just adds the input box: no
    -- resize, no jumping across the selection.
    preview_matches_chat = false,
    -- How the docked reply box behaves as you scroll the chat output:
    --   "pinned" — floats at the bottom of the view at all times (type while you read
    --              back through history). Its accent bar dims while you're scrolled up
    --              and brightens once you're seated at the bottom again.
    --   "serial" — sits after the last message and scrolls off-screen with the chat;
    --              reappears when you scroll back to the bottom.
    reply_dock = "pinned",
    -- Markdown renderer for the sidebar/popup turn bodies (inside obelus's bars/
    -- dividers/headers). Toggle live with
    -- :ObelusRenderer [markview|builtin|treesitter|render-markdown].
    --   "markview"        — markview.nvim renders tables/code/links (prettiest; needs the plugin)
    --   "builtin"         — obelus's own light in-house styling (no deps; always-clean bubble bg)
    --   "treesitter"      — raw Markdown + treesitter syntax highlighting (real lines, no conceal)
    --   "render-markdown" — render-markdown.nvim draws the boxes/tables/icons (needs the plugin;
    --                       opt-in only — auto never picks it)
    -- nil = auto: markview if installed, else builtin.
    renderer = nil,
    -- A stream interleaves prose with tool work ("let me check X…" [tools] "…the
    -- real answer") — the WHOLE streaming turn renders grey (the turn's Meta hl)
    -- while it's live; the answer turns white when the stream settles:
    --   "collapse" — keep ONLY the final block; the interim narration (and its
    --                blank-line separators) is dropped from the stored reply.
    --   "keep"     — keep the full narration, exactly as accumulated.
    narration = "collapse",

    -- Inline thread bands: how a comment's conversation shows at its spot in the
    -- buffer (native, collapsible review view — either a rooted hover popup or a
    -- virt_lines band that pushes code down).
    bands = {
      enabled = true, -- on by default for buffers with comments
      mode = "focus", -- "focus" (expand the comment under the cursor + pinned) | "all"
      separator = true, -- blank line above each inline band, so adjacent threads don't merge
      -- how a thread shows at its comment (toggle with <prefix>B / :ObelusBandStyle):
      --   "popup"  = a rooted hover float on the focused comment (overlays, scrollable)
      --   "inline" = virt_lines band (pushes code down)
      style = "popup",
      markdown = true, -- light inline-markdown styling of the body
      rules = true, -- horizontal rule bars delineating the band
      max_width = nil, -- cap band width; nil = full window text width
      -- cap band height: line count (>=1), fraction of window (0<n<1), or nil = 60%.
      -- Long threads paginate in place — scroll with <prefix>J/<prefix>K.
      max_height = 0.6,
    },

    -- Source highlight groups the thread tints blend from (all theme-driven).
    colors = {
      you = "DiagnosticInfo", -- accent for your turns
      agent = "DiagnosticOk", -- accent for agent turns
      meta = "Comment", -- metadata (range, timestamps)
      -- valid @mention accent (input box + chat bodies). nil = the theme's warn
      -- orange — chosen because it collides with none of the surface tints
      -- (input = accent, your turns = you, agent turns = agent).
      mention = nil,
      tint = 0.08, -- background blend strength (0 = none); kept subtle
      rule = 0.75, -- divider brightness: blend toward the turn colour (0..1, 1 = full)
      -- markview code-BLOCK background inside the bubble:
      --   nil   — seamless: exactly the agent bubble's bg (the block melts into the bubble)
      --   true  — a recessed box blended toward black/white (the old distinct look)
      --   <hl>/<0xRRGGBB> — an explicit background
      code = nil,
      -- markview inline `code` background inside the bubble:
      --   nil   — none: inline code inherits the bubble tint (no dark box), just a distinct fg
      --   true  — a subtle recessed box blended from the editor bg (the old look)
      --   <hl>/<0xRRGGBB> — an explicit background
      inline_code = nil,
      -- Visual-selection highlight INSIDE obelus chat windows (the theme's Visual blends
      -- into the tinted bubbles/code boxes): nil = obelus derives a contrast-boosted Visual
      -- from the theme; a hl group name or 0xRRGGBB overrides it ("Visual" restores the raw
      -- theme behavior). Chat windows only — Visual elsewhere is untouched.
      selection = nil,
    },
  },

  -- Pluggable AI backends. `default` = transport for :ObelusSubmit (batch);
  -- `dispatch` = transport for :ObelusDispatch (single comment, background).
  transport = {
    default = "sidekick",
    dispatch = "cli",
    sidekick = { name = "crush", focus = true },
    cli = {
      cmd = { "claude", "-p" }, -- headless agent; prompt appended as final arg
      stdin = false, -- true => pipe the prompt on stdin instead of as an arg
      -- Built-in per-CLI preset ("claude" | "antigravity"): fills the protocol
      -- knobs below + permissions.state; any key set alongside it overrides
      -- the preset's value (defaults < preset < your opts).
      preset = nil,
      -- Display name for the agent's chat turns ("### claude ↩" etc.); nil =
      -- the basename of cmd[1].
      name = nil,
      -- Extra environment for every spawn, merged OVER nvim's own env (nil =
      -- inherit untouched). The typical use is a profile/config-dir selector
      -- the CLI reads from the environment — e.g. `{ CLAUDE_CONFIG_DIR =
      -- "~/.claude-work" }` so the headless run uses the SAME login as your
      -- interactive sessions rather than whatever ~/.claude happens to hold.
      -- Values are passed verbatim (expand `~` yourself). Remember to add any
      -- such dir to permissions.state so the sandbox lets the CLI write it.
      env = nil,
      -- ── OS-level permission enforcement (see |obelus-permissions|). The
      -- CLI's own mode flags stay the SEMANTIC layer (they tell the model what
      -- it may do); this sandbox is the GUARANTEE — writes confined at the OS
      -- level to the project root + the dirs below. macOS: sandbox-exec;
      -- Linux: bwrap (bubblewrap). :ObelusPerms picks the live level.
      permissions = {
        enabled = true, -- false = never wrap (CLI-native permissions only)
        -- default level for new sessions: "read-only" (no project writes) |
        -- "project-edit" (writes confined to the project) | "unrestricted"
        -- (no sandbox wrap at all)
        level = "project-edit",
        -- nil = auto (sandbox-exec on macOS, bwrap on Linux); a wrapper name;
        -- function(cmd, ctx) -> cmd for a custom wrapper; false = off
        wrapper = nil,
        state = {}, -- CLI state dirs, writable in EVERY mode (presets fill this)
        write = {}, -- extra always-writable dirs
        -- nil = the default secrets deny-list (sandbox.DEFAULT_DENY_READ:
        -- ~/.ssh, ~/.gnupg, ~/.aws, ~/.netrc, ~/.config/gh, ~/Library/
        -- Keychains); {} = deny nothing; a list overrides
        deny_read = nil,
      },
      -- ── Per-CLI protocol knobs. The defaults are Claude Code's; together they
      -- describe ANY headless streaming CLI (e.g. Google's `agy`) — see
      -- |obelus-config-transport.cli| for a full non-claude example.
      -- How stdout is parsed while the agent streams:
      --   "stream-json" — Claude Code's `--output-format stream-json` events
      --   "text"        — raw stdout chunks ARE the reply (plain streaming)
      --   "jsonl"       — a generic line-JSON event stream, normalized by
      --                   `events` below (e.g. codex --json)
      output = "stream-json",
      -- REQUIRED when output = "jsonl": function(decoded_event) -> any of
      -- { delta = "chunk", session = "id", final = "whole reply" } (nil =
      -- ignore the event). Presets ship these for their CLIs.
      events = nil,
      -- The prompt's place on the argv: nil appends it as the trailing arg
      -- (claude); a flag string appends `<flag> <prompt>` instead (e.g. "-p"
      -- for agy, whose prompt is the VALUE of -p, not a positional).
      prompt_flag = nil,
      -- Flag NAMES obelus passes itself (so don't bake them into `cmd`):
      --   model  — per send-mode model flag ("--model"); false = never pass one
      --   resume — session-resume flag ("--resume", agy: "--conversation");
      --            a function(cmd, session_id) -> cmd when resume isn't a
      --            flag pair (codex's `exec resume <id>` subcommand);
      --            false = the CLI can't resume (use transport.batch.mode =
      --            "stateless")
      --   stream — EXTRA argv appended to every spawn; nil = claude's
      --            { --output-format stream-json --verbose
      --              --include-partial-messages }; {} = append nothing (a
      --            text CLI that just streams)
      flags = { model = nil, resume = nil, stream = nil },
      -- The read-only swap :ObelusEdits applies to every NEW spawn while edits
      -- are off. nil = claude's (strip --permission-mode <v>, append
      -- `--permission-mode plan`). A table { strip = { value-taking flags to
      -- drop }, strip_flags = { valueless flags to drop }, args = { argv to
      -- append } } — e.g. agy: { strip = { "--mode" }, strip_flags =
      -- { "--dangerously-skip-permissions" }, args = { "--mode", "plan" } } —
      -- or a function(cmd) -> cmd for anything the table can't express.
      plan = nil,
      -- Session-id capture for CLIs whose stream carries none (output = "text"):
      -- { flag = "--log-file", pattern = "conversation=([%x%-]+)" } makes every
      -- spawn write a private temp log via `flag`, then the first `pattern`
      -- match becomes the session id (agy logs
      -- "Print mode: conversation=<uuid>"). nil = the stream's own session
      -- events (claude).
      session = nil,
      -- Per send-mode models (nil = whatever the cmd / account default is). obelus
      -- passes the model flag itself, so DON'T also bake one into `cmd`.
      models = {
        send = nil, -- normal chat reply  (<CR> in the reply box)  — your "harder" model
        fast = nil, -- "send fast"     (<M-CR> in the reply box) — a quicker/cheaper model
        batch = nil, -- the batch submit (<prefix>s) — falls back to `send` when nil
        -- Per-TAG overrides for tag-scoped work (the tag thread, replies on its
        -- members, batch rounds): `tags = { auth = "opus" }` makes everything
        -- concerning #auth use that model; unlisted tags fall back to `batch`.
        tags = {},
      },
    },
    -- Continuable batch conversations: send related comments to ONE agent and keep
    -- talking to it across rounds (shared context). Only the session-capable transport
    -- (cli) can capture + resume a session, so batch submit routes there. <prefix>s
    -- creates a Batch + captures its session; <prefix>S continues it (next round).
    batch = {
      enabled = true, -- <prefix>s creates a continuable Batch (vs a one-shot send)
      transport = "cli", -- session-capable backend that captures + resumes the session
      mode = "session", -- "session" (--resume the shared session) | "stateless" (re-serialize)
      object = false, -- Phase 2: surface the Batch as a first-class meta-thread in the sidebar
      prompt = "diff", -- per-round prompt: "diff" (delta only) | "full" (re-serialize each round)
    },
    file = { path = ".ai/review.md" },
    clear_on_submit = false, -- mark "sent" (false) vs delete (true) after submit
    notify = false, -- toast when an agent run finishes/fails (off by default; :ObelusJobs has the log)
    -- Agent write-back protocol: inject instructions to write a per-job
    -- .ai/review-actions-<key>.json (resolve / needs_response / reply / move),
    -- then apply it after the run.
    actions = true,
    -- Use that triage protocol for interactive CHAT replies too? Off by default — in
    -- a conversation it makes the agent write a summary that replaces its real reply.
    chat_actions = false,
  },

  -- Background-job spinner. "auto" | "inline" | "corner" | "statusline" | "off".
  progress = { display = "auto" },

  input = {
    -- "@" in an obelus input buffer (the docked reply box, the quick-reply
    -- composer): false disables it entirely; true (the default) is sugar for
    -- the table below; a table overrides individual fields.
    --   picker     — fall back to a file picker (fzf-lua if installed, else
    --                 vim.ui.select) when no completion engine is active.
    --   completion — "auto" (blink.cmp if installed, else nvim-cmp, else
    --                 neither), "blink"/"cmp" to force one (warns once + falls
    --                 back to the picker if that plugin isn't present), or
    --                 false to never use a completion engine. When an engine
    --                 IS active it owns "@" — the picker keymap is not bound.
    --   send       — what an @mention MEANS to the agent when the message is
    --                 sent: "reference" (default) appends one note telling it
    --                 the @paths are project-relative files to read itself;
    --                 "inline" embeds each mentioned file's contents in the
    --                 prompt (capped per file and in total — an @'d lockfile
    --                 can't blow the context).
    mention = true,
  },

  keys = {
    prefix = "<leader>o", -- set keys = false to skip default mappings
    -- skip specific default mappings by suffix (the letter after the prefix), e.g.
    -- keys.disabled = { "X", "T" } to skip the "clear all" / "toggle global" maps.
    disabled = {},
    -- hold Alt and d/u to scroll a long inline band in place (half-page). Set
    -- band_scroll = false to disable, or add line_down/line_up = "<A-j>"/"<A-k>"
    -- if those are free for you. <prefix>J/<prefix>K also scroll.
    band_scroll = { down = "<A-d>", up = "<A-u>" },
    -- Full replacement of a default mapping's lhs, by MAPSPEC suffix: a string is
    -- the new lhs (used VERBATIM, not appended to `prefix`), `false` disables it
    -- (same effect as listing it in `disabled`). e.g. `overrides = { s = "<leader>gs",
    -- J = false }`. An override that lands OUTSIDE `prefix` still gets a real mapping,
    -- but drops out of the which-key <prefix> group (see |obelus-keymaps|).
    overrides = {},
    -- Chat-surface key bindings (the docked reply box + the quick-reply composer):
    -- name -> lhs string, or `false` to disable. Unset names keep today's default —
    -- see |obelus-config-keys.chat| for the full name -> default table.
    chat = {},
    -- LIST-mode key bindings — the review list/chat shared panel buffer (section D,
    -- panel.lua's maps()): name -> lhs string, or `false` to disable. Several of
    -- these ALSO act in chat mode via the SAME physical binding (one keymap, one
    -- name — not duplicated into keys.chat). Unset names keep today's default —
    -- see |obelus-config-keys.list| for the full name -> default table.
    list = {},
  },
}

---@class obelus.Config.Render
---@field bands obelus.Config.Render.Bands

-- input.mention's expanded shape once normalized from the true|false|table sugar.
local MENTION_DEFAULTS = { picker = true, completion = "auto", send = "reference" }

---@class obelus.Config.Render.Bands
---@field enabled boolean
---@field mode "focus"|"all"
---@field separator boolean
---@field style "popup"|"inline"
---@field markdown boolean
---@field rules boolean
---@field max_width integer|nil
---@field max_height number|nil

M.options = vim.deepcopy(M.defaults)

-- Session-scoped UI toggles. They OVERRIDE options without mutating them, so
-- re-running setup() (e.g. a plugin manager reload) never reverts a live toggle.
-- nil = never toggled (fall through to options); set_renderer("auto") stores the
-- string "auto" — an EXPLICIT auto that still overrides an options.render.renderer.
-- The one exception is `transparent`: it IS written through to options (M.transparent).
M.ui =
  { renderer = nil, mode = nil, band_style = nil, show_resolved = nil, hints = nil, perms = nil, transparent = nil }

---The effective plain look (render.transparent). The session toggle
---(:ObelusTransparent / <prefix>O) is kept in config.ui.transparent and written
---through to options.render.transparent, the one flag every surface reads; setup()
---writes it through again, so a re-run of setup() keeps the toggle. Until the
---first toggle this is the configured value. In memory only, never saved.
---@return boolean
function M.transparent()
  return (M.options.render or {}).transparent == true
end

---The live permission level (global, session-scoped; :ObelusPerms /
---set_perms): "read-only" | "project-edit" | "unrestricted". Falls back to
---transport.cli.permissions.level (default "project-edit") when never toggled.
---@return "read-only"|"project-edit"|"unrestricted"
function M.perms_level()
  if M.ui.perms ~= nil then
    return M.ui.perms
  end
  local p = (M.options.transport.cli or {}).permissions or {}
  return p.level or "project-edit"
end

---Whether agents may APPLY EDITS — now derived from the permission level
---(read-only = no). false makes every NEW cli spawn read-only: the transport
---swaps in the CLI's plan mode (transport.cli.plan) AND the sandbox denies
---project writes. In-flight agents keep the mode they started with.
---@return boolean
function M.edits_enabled()
  return M.perms_level() ~= "read-only"
end

---An ask-mode knob with the default filled in (validate() nils a bad value
---rather than resetting it, so readers go through here).
---@param key "model"|"context"|"lines"|"max_lines"|"scratch"
function M.ask_opt(key)
  local a = M.options.ask or {}
  local v = a[key]
  if v == nil then
    return M.defaults.ask[key]
  end
  return v
end

---The model an ask send uses: ask.model names a transport.cli.models slot
---("fast" | "send" | "batch", each with the usual fallback to `send`) or is a
---literal model id passed verbatim. nil = the CLI's own default.
function M.ask_model()
  local models = (M.options.transport.cli or {}).models or {}
  local which = M.ask_opt("model")
  if which == "fast" then
    return models.fast or models.send
  elseif which == "batch" then
    return models.batch or models.send
  elseif which == "send" then
    return models.send
  end
  return which
end

---Display name for the agent's chat turns: transport.cli.name, else the
---basename of transport.cli.cmd[1] ("claude", "agy", …); the sidekick name
---when the DISPATCH transport is sidekick. "agent" only as a last resort.
---@return string
function M.agent_label()
  local t = M.options.transport or {}
  if t.dispatch == "sidekick" then
    local n = (t.sidekick or {}).name
    if type(n) == "string" and n ~= "" then
      return n
    end
  end
  local c = t.cli or {}
  if type(c.name) == "string" and c.name ~= "" then
    return c.name
  end
  local exe = (c.cmd or {})[1]
  if type(exe) == "string" and exe ~= "" then
    return vim.fn.fnamemodify(exe, ":t")
  end
  return "agent"
end

---Effective engagement modality: the session override if one was ever set
---(:ObelusMode / toggle_mode), else options.mode.
---@return "inline"|"sidebar"
function M.mode()
  if M.ui.mode ~= nil then
    return M.ui.mode
  end
  return M.options.mode
end

---Resolve one keys.chat[name] binding, shared by the docked reply box
---(panel.lua's open_input/maps) and the quick-reply composer (render.lua's
---M.compose) so both surfaces read the same table. `default` is today's
---hardcoded key: nil (unset) keeps it; `false` disables the binding (the caller
---must skip vim.keymap.set entirely); a string is the user's replacement lhs.
---@param name string
---@param default string
---@return string|false
function M.chat_key(name, default)
  local chat = (M.options.keys or {}).chat
  local v = chat and chat[name]
  if v == nil then
    return default
  end
  return v
end

---Resolve one keys.list[name] binding — the review list/chat shared panel
---buffer's own bindings (panel.lua's maps()), mirroring M.chat_key above.
---Several names act in BOTH list and chat mode (one keymap on the shared
---buffer, never duplicated into keys.chat) — see |obelus-config-keys.list| for
---the full name -> default table and which ones are dual-mode.
---@param name string
---@param default string
---@return string|false
function M.list_key(name, default)
  local list = (M.options.keys or {}).list
  local v = list and list[name]
  if v == nil then
    return default
  end
  return v
end

-- Compact glyphs for common special lhs strings in keybind-hint footers
-- (render.hints); anything not listed here (a plain letter, or a user's own
-- custom rebind) prints VERBATIM so a hint never lies about the real key.
local PRETTY_KEY = {
  ["<CR>"] = "⏎",
  ["<M-CR>"] = "⌥⏎",
  ["<M-b>"] = "⌥b",
  ["<C-s>"] = "^s",
  ["<S-Tab>"] = "⇧⇥",
  ["<Tab>"] = "⇥",
  ["<Esc>"] = "esc",
}

---Pretty-print a keymap lhs for a hint-footer segment.
---@param lhs string
---@return string
function M.pretty_key(lhs)
  return PRETTY_KEY[lhs] or lhs
end

---One hint-footer segment ("⏎ send") for keys.chat[name], or nil when that
---binding is disabled (`false`) — the caller just omits a nil segment, so a
---disabled key silently drops out of the footer instead of showing a dead
---hint. Shared by panel.lua's docked reply box footer and render.lua's
---quick-reply composer footer (section C) — both must reflect a rebound or
---disabled key, never the hardcoded default.
---@param name string
---@param default string
---@param label string
---@return string|nil
function M.chat_hint(name, default, label)
  local lhs = M.chat_key(name, default)
  if not lhs then
    return nil
  end
  return M.pretty_key(lhs) .. " " .. label
end

-- Warn once per distinct bad value (path + value + allowed set both baked into the
-- message, so a different typo/path warns again but the same one doesn't spam).
-- `allowed` may itself contain non-strings (e.g. input.mention.completion's
-- `false`) — table.concat requires strings/numbers, so stringify first.
local function warn_enum(path, given, allowed)
  local shown = {}
  for i, a in ipairs(allowed) do
    shown[i] = tostring(a)
  end
  vim.notify_once(
    string.format(
      "obelus: %s = %s is invalid (expected one of: %s) — using the default",
      path,
      vim.inspect(given),
      table.concat(shown, " | ")
    ),
    vim.log.levels.WARN
  )
end

local function is_allowed(v, allowed)
  for _, a in ipairs(allowed) do
    if v == a then
      return true
    end
  end
  return false
end

-- Validate `opts[key]` against `allowed`; a disallowed non-nil value warns once and
-- resets the field to `default`. `allow_nil` marks nil itself as a legal value (e.g.
-- render.renderer's nil == auto) that should neither warn nor be replaced.
local function enum(opts, key, path, allowed, default, allow_nil)
  local v = opts[key]
  if v == nil then
    if not allow_nil then
      opts[key] = default
    end
    return
  end
  if not is_allowed(v, allowed) then
    warn_enum(path, v, allowed)
    opts[key] = default
  end
end

-- Validate a boolean-typed field: anything other than `true`/`false` warns once and
-- resets to `default`. render.hints used to be a { chat, compose } table —
-- normalize_hints (below) coerces that shape to a boolean before this ever runs, so
-- by the time validate() gets here only a genuinely bad value (a string, a number,
-- some other stray table) trips this.
local function boolean(opts, key, path, default)
  local v = opts[key]
  if type(v) ~= "boolean" then
    vim.notify_once(
      string.format("obelus: %s = %s is invalid (expected true|false) — using the default", path, vim.inspect(v)),
      vim.log.levels.WARN
    )
    opts[key] = default
  end
end

-- keys.overrides / keys.chat: sparse maps of name -> lhs string, or `false` to
-- disable that one binding. A bad VALUE only drops that one entry (warn once, same
-- "garbage in, defaults out" idiom as boolean()/enum()) rather than resetting the
-- whole table — one typo'd override shouldn't cost every other one.
local function validate_key_map(t, path)
  if type(t) ~= "table" then
    return
  end
  for k, v in pairs(t) do
    if type(v) ~= "string" and v ~= false then
      vim.notify_once(
        string.format(
          "obelus: %s.%s = %s is invalid (expected string|false) — ignored",
          path,
          tostring(k),
          vim.inspect(v)
        ),
        vim.log.levels.WARN
      )
      t[k] = nil
    end
  end
end

-- A scalar where a config TABLE belongs (e.g. `render = false`, `transport = 0`)
-- would crash the normalize/validate passes below with an index error — restore the
-- default subtable and warn once instead. `keys = false` is exempt (documented:
-- skip the default mappings entirely), as are the false-table shorthands
-- normalize_false_tables handles right after this.
local function ensure_table(parent, key, path, default)
  if type(parent[key]) ~= "table" then
    vim.notify_once("obelus: " .. path .. " must be a table — using the defaults", vim.log.levels.WARN)
    parent[key] = vim.deepcopy(default)
  end
end

local function ensure_tables(o)
  ensure_table(o, "persist", "persist", M.defaults.persist)
  ensure_table(o, "ask", "ask", M.defaults.ask)
  ensure_table(o, "view", "view", M.defaults.view)
  ensure_table(o, "render", "render", M.defaults.render)
  ensure_table(o, "progress", "progress", M.defaults.progress)
  ensure_table(o, "input", "input", M.defaults.input)
  ensure_table(o, "transport", "transport", M.defaults.transport)
  ensure_table(o.transport, "batch", "transport.batch", M.defaults.transport.batch)
  ensure_table(o.transport, "cli", "transport.cli", M.defaults.transport.cli)
  ensure_table(o.transport.cli, "flags", "transport.cli.flags", {})
  ensure_table(o.transport.cli, "permissions", "transport.cli.permissions", M.defaults.transport.cli.permissions)
  ensure_table(o.transport.cli, "models", "transport.cli.models", M.defaults.transport.cli.models)
  ensure_table(o.transport.cli.models, "tags", "transport.cli.models.tags", {})
  if o.render.bands ~= false then -- false is the documented all-off shorthand (normalized below)
    ensure_table(o.render, "bands", "render.bands", M.defaults.render.bands)
  end
  ensure_table(o.render, "annotations", "render.annotations", M.defaults.render.annotations)
  ensure_table(o.render, "colors", "render.colors", M.defaults.render.colors)
  -- `keys = false` is the documented all-off shorthand (skip every default mapping) —
  -- exempt here, same as render.bands = false above; keys.overrides/keys.chat are
  -- meaningless with no mappings to override.
  if o.keys ~= false then
    ensure_table(o, "keys", "keys", M.defaults.keys)
    ensure_table(o.keys, "overrides", "keys.overrides", M.defaults.keys.overrides)
    ensure_table(o.keys, "chat", "keys.chat", M.defaults.keys.chat)
    ensure_table(o.keys, "list", "keys.list", M.defaults.keys.list)
  end
end

-- render.bands == false is a documented "all off" shorthand, but
-- tbl_deep_extend("force", ...) REPLACES the whole subtable with the boolean `false`
-- rather than merging — so `(cfg.bands or {}).enabled ~= false` at every call site
-- silently reads an empty table and re-enables bands. Normalize false → the real
-- all-off shape before anything else touches it. `keys = false` is NOT normalized
-- here — it's documented to mean "skip mappings entirely" and stays a bare boolean.
local function normalize_false_tables(o)
  if o.render.bands == false then
    -- style/mode/separator/markdown/... keep their defaults — they're inert while
    -- disabled, and keeps re-enabling (bands.enabled = true) a one-key change.
    o.render.bands = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults.render.bands), { enabled = false })
  end
end

-- MIGRATION: render.hints was a { chat, compose } table; it's now a single boolean
-- (see config.defaults.render.hints). A user-passed table coerces to `true` if ANY of
-- its values was true, else `false` — so a config that had SOME hints already on
-- doesn't go fully silent. Runs after ensure_tables, so o.render is guaranteed a table.
local function normalize_hints(o)
  if type(o.render.hints) ~= "table" then
    return
  end
  local any = false
  for _, v in pairs(o.render.hints) do
    if v == true then
      any = true
      break
    end
  end
  vim.notify_once(
    "obelus: render.hints is a single boolean now (was { chat = ..., compose = ... }) — using " .. tostring(any),
    vim.log.levels.WARN
  )
  o.render.hints = any
end

-- input.mention: false | true | { picker?, completion? }. Runs after ensure_tables
-- (o.input is guaranteed a table by then). `false` is left alone — attach() short-
-- circuits on it, so it never becomes a table. `true` expands to MENTION_DEFAULTS.
-- A table merges over MENTION_DEFAULTS, so `{ completion = "cmp" }` still implies
-- `picker = true`. Anything else (a number, a string, ...) warns once and resets to
-- the default table, same "garbage in, defaults out" idiom as boolean()/enum().
local function normalize_mention(o)
  local v = o.input.mention
  if v == false then
    return
  end
  if v == true then
    o.input.mention = vim.deepcopy(MENTION_DEFAULTS)
    return
  end
  if type(v) == "table" then
    o.input.mention = vim.tbl_deep_extend("force", vim.deepcopy(MENTION_DEFAULTS), v)
    return
  end
  vim.notify_once(
    string.format(
      "obelus: input.mention = %s is invalid (expected false|true|table) — using the default",
      vim.inspect(v)
    ),
    vim.log.levels.WARN
  )
  o.input.mention = vim.deepcopy(MENTION_DEFAULTS)
end

-- One-time "removed — use X" warning per OLD key actually found in `raw_parent` (the
-- user's RAW opts subtable — never the merged/normalized copy, so the warning fires
-- on exactly what the user wrote). This is a clean break, not a migration: clears the
-- stale key from `merged_parent` too, so `config.options` never carries old-shape
-- leftovers forward — the value is fully ignored, not just unconsulted.
local function warn_and_clear(raw_parent, merged_parent, key, msg)
  if raw_parent and raw_parent[key] ~= nil then
    vim.notify_once("obelus: " .. msg, vim.log.levels.WARN)
    merged_parent[key] = nil
  end
end

-- Runs after ensure_tables, so merged.render / merged.transport.cli are guaranteed
-- tables. Guards raw opts.render/opts.transport/opts.transport.cli with type checks
-- (opts is unvalidated input, so any of them could be scalar garbage).
local function warn_removed(opts, merged)
  warn_and_clear(opts, merged, "engage", "engage is removed — use `mode` instead")

  local r = type(opts.render) == "table" and opts.render or nil
  local mr = merged.render
  warn_and_clear(r, mr, "thread", "render.thread is removed — its keys merged into render.bands")
  warn_and_clear(
    r,
    mr,
    "popup_anchor",
    "render.popup_anchor is removed — render.preview_matches_chat is the one knob"
  )
  warn_and_clear(r, mr, "popup_width", "render.popup_width is removed — render.preview_matches_chat is the one knob")
  warn_and_clear(r, mr, "markview", 'render.markview is removed — use render.renderer = "markview"|"builtin"')
  warn_and_clear(r, mr, "signs", "render.signs is removed — moved into render.annotations.signs")
  warn_and_clear(r, mr, "sign_text", "render.sign_text is removed — moved into render.annotations.sign")
  warn_and_clear(r, mr, "sign_hl", "render.sign_hl is removed — moved into render.annotations.sign_hl")
  warn_and_clear(r, mr, "virt_text", "render.virt_text is removed — moved into render.annotations.preview")
  warn_and_clear(r, mr, "virt_text_hl", "render.virt_text_hl is removed — moved into render.annotations.preview_hl")
  warn_and_clear(
    r,
    mr,
    "virt_text_prefix",
    "render.virt_text_prefix is removed — moved into render.annotations.preview_prefix"
  )
  warn_and_clear(
    r,
    mr,
    "resolved_sign",
    "render.resolved_sign is removed — moved into render.annotations.resolved_sign"
  )
  warn_and_clear(
    r,
    mr,
    "show_resolved",
    "render.show_resolved is removed — moved into render.annotations.show_resolved"
  )

  local t = type(opts.transport) == "table" and opts.transport or nil
  local cli = t and type(t.cli) == "table" and t.cli or nil
  local mc = merged.transport.cli
  warn_and_clear(cli, mc, "model", "transport.cli.model is removed — moved into transport.cli.models.send")
  warn_and_clear(cli, mc, "fast_model", "transport.cli.fast_model is removed — moved into transport.cli.models.fast")
  warn_and_clear(
    cli,
    mc,
    "batch_model",
    "transport.cli.batch_model is removed — moved into transport.cli.models.batch"
  )
end

-- transport.cli's per-CLI protocol knobs all treat nil as "the claude default",
-- so only a WRONG-TYPED value warns + resets (to nil — i.e. back to that
-- default). `ok(v)` decides validity; `want` is the human-readable expectation.
local function typed(opts, key, path, want, ok)
  local v = opts[key]
  if v == nil or ok(v) then
    return
  end
  vim.notify_once(
    string.format("obelus: %s = %s is invalid (expected %s) — using the default", path, vim.inspect(v), want),
    vim.log.levels.WARN
  )
  opts[key] = nil
end

local function validate(o)
  enum(o, "mode", "mode", { "inline", "sidebar" }, M.defaults.mode)
  enum(o.persist, "backend", "persist.backend", { "data", "jsonl" }, M.defaults.persist.backend)
  enum(o.view, "default", "view.default", { "buffer", "quickfix", "split" }, M.defaults.view.default)
  enum(
    o.render,
    "renderer",
    "render.renderer",
    { "markview", "builtin", "treesitter", "render-markdown" },
    M.defaults.render.renderer,
    true -- nil == auto: legal, not a typo
  )
  enum(o.render, "reply_dock", "render.reply_dock", { "pinned", "serial" }, M.defaults.render.reply_dock)
  enum(o.render, "narration", "render.narration", { "collapse", "keep" }, M.defaults.render.narration)
  boolean(o.render, "preview_matches_chat", "render.preview_matches_chat", M.defaults.render.preview_matches_chat)
  boolean(o.render, "hints", "render.hints", M.defaults.render.hints)
  if o.input.mention ~= false then
    boolean(o.input.mention, "picker", "input.mention.picker", MENTION_DEFAULTS.picker)
    enum(
      o.input.mention,
      "completion",
      "input.mention.completion",
      { "auto", "blink", "cmp", false },
      MENTION_DEFAULTS.completion
    )
    enum(o.input.mention, "send", "input.mention.send", { "reference", "inline" }, MENTION_DEFAULTS.send)
  end
  enum(o.render.bands, "style", "render.bands.style", { "popup", "inline" }, M.defaults.render.bands.style)
  enum(o.render.bands, "mode", "render.bands.mode", { "focus", "all" }, M.defaults.render.bands.mode)
  enum(
    o.progress,
    "display",
    "progress.display",
    { "auto", "inline", "corner", "statusline", "off" },
    M.defaults.progress.display
  )
  enum(o.transport.batch, "mode", "transport.batch.mode", { "session", "stateless" }, M.defaults.transport.batch.mode)
  enum(o.transport.batch, "prompt", "transport.batch.prompt", { "diff", "full" }, M.defaults.transport.batch.prompt)
  -- ask: `typed` resets a bad value to nil, so every reader falls back to the
  -- default itself (M.ask_opt) — keeps the knobs free-form (any model id, any
  -- integer) without a reset-to-default helper per shape
  local function positive_int(v)
    return type(v) == "number" and v == math.floor(v) and v > 0
  end
  typed(o.ask, "model", "ask.model", '"fast"|"send"|"batch"|<model id>', function(v)
    return type(v) == "string" and v ~= ""
  end)
  typed(o.ask, "context", "ask.context", '"function"|"lines"|integer', function(v)
    return v == "function" or v == "lines" or positive_int(v)
  end)
  typed(o.ask, "lines", "ask.lines", "integer > 0", positive_int)
  typed(o.ask, "max_lines", "ask.max_lines", "integer > 0", positive_int)
  boolean(o.ask, "scratch", "ask.scratch", M.defaults.ask.scratch)
  local cli = o.transport.cli
  enum(cli, "output", "transport.cli.output", { "stream-json", "text", "jsonl" }, M.defaults.transport.cli.output)
  typed(cli, "events", "transport.cli.events", "function|nil", function(v)
    return type(v) == "function"
  end)
  if cli.output == "jsonl" and type(cli.events) ~= "function" then
    vim.notify_once(
      'obelus: transport.cli.output = "jsonl" needs an `events` mapper function — falling back to "stream-json"',
      vim.log.levels.WARN
    )
    cli.output = M.defaults.transport.cli.output
  end
  typed(cli, "prompt_flag", "transport.cli.prompt_flag", "string|nil", function(v)
    return type(v) == "string"
  end)
  typed(cli, "plan", "transport.cli.plan", "table|function|nil", function(v)
    return type(v) == "table" or type(v) == "function"
  end)
  typed(cli, "session", "transport.cli.session", "{ flag|command, pattern? }|nil", function(v)
    return type(v) == "table" and (type(v.flag) == "string" or type(v.command) == "table")
  end)
  typed(cli.flags, "model", "transport.cli.flags.model", "string|false|nil", function(v)
    return type(v) == "string" or v == false
  end)
  typed(cli.flags, "resume", "transport.cli.flags.resume", "string|function|false|nil", function(v)
    return type(v) == "string" or type(v) == "function" or v == false
  end)
  typed(cli.flags, "stream", "transport.cli.flags.stream", "table|nil", function(v)
    return type(v) == "table"
  end)
  typed(cli, "name", "transport.cli.name", "string|nil", function(v)
    return type(v) == "string"
  end)
  typed(cli, "env", "transport.cli.env", "{ NAME = string }|nil", function(v)
    if type(v) ~= "table" then
      return false
    end
    for k, val in pairs(v) do
      if type(k) ~= "string" or type(val) ~= "string" then
        return false
      end
    end
    return true
  end)
  local perms = cli.permissions
  boolean(perms, "enabled", "transport.cli.permissions.enabled", true)
  enum(
    perms,
    "level",
    "transport.cli.permissions.level",
    { "read-only", "project-edit", "unrestricted" },
    M.defaults.transport.cli.permissions.level
  )
  typed(perms, "wrapper", "transport.cli.permissions.wrapper", "string|function|false|nil", function(v)
    return type(v) == "string" or type(v) == "function" or v == false
  end)
  typed(perms, "state", "transport.cli.permissions.state", "table", function(v)
    return type(v) == "table"
  end)
  typed(perms, "write", "transport.cli.permissions.write", "table", function(v)
    return type(v) == "table"
  end)
  typed(perms, "deny_read", "transport.cli.permissions.deny_read", "table|nil", function(v)
    return type(v) == "table"
  end)
  if o.keys ~= false then
    validate_key_map(o.keys.overrides, "keys.overrides")
    validate_key_map(o.keys.chat, "keys.chat")
    validate_key_map(o.keys.list, "keys.list")
  end
end

---@param opts? table
function M.setup(opts)
  opts = opts or {}
  local merged = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts)

  -- transport.cli.preset ("claude" | "antigravity"): re-merge the cli table as
  -- defaults < preset < user opts, so a key set ALONGSIDE `preset` overrides
  -- the preset's value. Runs before ensure_tables/validate — the result is
  -- validated like any hand-written config.
  local user_cli = type(opts.transport) == "table" and type(opts.transport.cli) == "table" and opts.transport.cli or nil
  if user_cli and user_cli.preset ~= nil then
    local preset = type(user_cli.preset) == "string" and require("obelus.presets")[user_cli.preset] or nil
    if preset then
      merged.transport.cli =
        vim.tbl_deep_extend("force", vim.deepcopy(M.defaults.transport.cli), vim.deepcopy(preset), user_cli)
      -- tbl_deep_extend merges LISTS index-wise — a user cmd/flags.stream/etc.
      -- SHORTER than the preset's would come out spliced ({"mycli","exec",…}).
      -- A list the user wrote must win wholesale, at any depth.
      local function lists_win(user, out)
        for k, v in pairs(user) do
          if type(v) == "table" and vim.islist(v) then
            out[k] = vim.deepcopy(v)
          elseif type(v) == "table" and type(out[k]) == "table" then
            lists_win(v, out[k])
          end
        end
      end
      lists_win(user_cli, merged.transport.cli)
    else
      local names = vim.tbl_keys(require("obelus.presets"))
      table.sort(names)
      vim.notify_once(
        "obelus: transport.cli.preset = "
          .. vim.inspect(user_cli.preset)
          .. " is unknown (expected "
          .. table.concat(names, " | ")
          .. ") — ignored",
        vim.log.levels.WARN
      )
      merged.transport.cli.preset = nil
    end
  end

  ensure_tables(merged)
  normalize_false_tables(merged)
  normalize_hints(merged)
  normalize_mention(merged)
  warn_removed(opts, merged)
  validate(merged)

  if type(merged.root) == "string" then
    local r = merged.root
    merged.root = function()
      return r
    end
  end

  M.options = merged
  -- the plain-look session toggle outlives a re-run of setup() (see M.transparent)
  if M.ui.transparent ~= nil and type(M.options.render) == "table" then
    M.options.render.transparent = M.ui.transparent
  end
  -- M.ui is intentionally NOT reset here: session toggles (:ObelusRenderer,
  -- :ObelusMode, band style, show-resolved, hints) must survive a re-run of setup().
  return M.options
end

return M
