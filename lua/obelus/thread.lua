local format = require("obelus.format")
local config = require("obelus.config")
local mention = require("obelus.mention")

-- the left accent bar glyph (tunable: render.bar, e.g. "▌"/"█" for thicker)
local function barchar()
  return (config.options.render or {}).bar or "▎"
end

-- Strip zero-width characters (U+200B/C/D, U+FEFF) the agent sometimes inserts to
-- escape nested ``` fences. They render literally as <200b> and break fence/markdown
-- parsing (prose gets treated as code → wrong colour). Applied at RENDER time so it
-- also cleans up replies already in the history, without touching the stored text.
local function sanitize(s)
  if not s or s == "" then
    return s
  end
  return (s:gsub("\226\128[\139\140\141]", ""):gsub("\239\187\191", ""))
end

-- Renders a comment as a full-width inline "band" (extmark virt_lines, so it
-- occupies real vertical space and pushes code down — no floating box). Style is
-- borrowed from the inline-diagnostic plugins: a left accent bar + a background
-- tint blended from the theme, with light inline-markdown styling of the body.
local M = {}

-- Serialize a comment's conversation as plain Markdown (for a real buffer rendered
-- by a markdown plugin like markview). Turns become sections separated by rules;
-- the rooted code snippet is a fenced block. No obelus chrome — the renderer owns it.
function M.to_markdown(comment)
  local store = require("obelus.store")
  local out = {}
  local function add(s)
    for _, l in ipairs(vim.split(s, "\n", { plain = true })) do
      out[#out + 1] = l
    end
  end
  for i, t in ipairs(store.turns(comment)) do
    if i > 1 then
      add("")
      add("---")
      add("")
    end
    local who = t.author == "agent" and ("### " .. config.agent_label() .. " ↩") or "### you"
    if i == 1 then
      who = who .. "  ·  `" .. format.range_label(comment) .. "`"
    end
    add(who)
    add("")
    if i == 1 and comment.selected_text and #comment.selected_text > 0 then
      add("```" .. (comment.ft or comment.filetype or ""))
      for _, l in ipairs(comment.selected_text) do
        add(l)
      end
      add("```")
      add("")
    end
    add(sanitize(t.text) or "")
  end
  return out
end

-- color helpers ------------------------------------------------------------

local function channels(c)
  return math.floor(c / 65536) % 256, math.floor(c / 256) % 256, c % 256
end

local function blend(fg, bg, alpha)
  local fr, fgc, fb = channels(fg)
  local br, bgc, bb = channels(bg)
  local r = math.floor(fr * alpha + br * (1 - alpha) + 0.5)
  local g = math.floor(fgc * alpha + bgc * (1 - alpha) + 0.5)
  local b = math.floor(fb * alpha + bb * (1 - alpha) + 0.5)
  return r * 65536 + g * 256 + b
end

-- Does nvim take @a for this @a.b, which reads back as {}? It does when @a.b is
-- unset or cleared, not when it is set to {}. Neither a read of the group nor the
-- full table tells those apart; highlight completion does: it leaves out unset and
-- cleared groups, prints nothing and makes nothing. It is asked for "@", not for
-- the name: with 'wildoptions' "fuzzy" a capital in the pattern misses a small
-- letter in the group. A failed query is an error, not an answer: color() then
-- gives no colour, as for a failed read.
local function takes_parent(name)
  local key = name:upper() -- group names ignore case
  for _, set in ipairs(vim.fn.getcompletion("@", "highlight")) do
    if set:upper() == key then
      return false
    end
  end
  return true
end

-- What nvim_get_hl's link = false returns, but never through a window's
-- 'winhighlight': link = false resolves through the CURRENT window's remaps, so
-- from a reply box (Normal mapped to ObelusInput) the theme's Normal reads back as
-- our own group. A one-step read ignores the remaps, so this takes nvim's steps
-- itself: a link, else an unset @a.b's parent @a, 100 steps in all. Each group is
-- read once and none is created (create = false).
local function theme_hl(name)
  if #name > 200 or name:find("[^%w_.@-]") then
    return {} -- nvim refuses the name; its parents must not answer for it
  end
  local defs, seen = {}, {} -- step -> definition, name -> step
  for step = 0, 100 do
    local key = name:upper() -- group names ignore case
    local first = seen[key]
    if first then -- a loop: the group nvim is at when its 100 steps run out
      return defs[first + (100 - first) % (step - first)]
    end
    local h = vim.api.nvim_get_hl(0, { name = name, create = false })
    defs[step], seen[key] = h, step
    local parent = next(h) == nil and name:match("^(@.*)%.[^.]*$")
    if h.link then
      name = h.link
    elseif parent and takes_parent(name) then
      name = parent
    else
      return h
    end
  end
  return defs[100]
end

local function color(name, attr)
  local ok, h = pcall(theme_hl, name)
  if ok and h and h[attr] then
    return h[attr]
  end
end

-- The theme resolver: the colours setup_highlights() paints with are computed
-- here, from THEME groups only (never from Obelus* groups, so it is ordering-safe
-- w.r.t. the ColorScheme autocmd). Exposed read-only through M.palette() so other
-- obelus surfaces (the margin) derive their groups from the same values. The
-- chat-window Visual (`render.colors.selection`) is NOT resolved here: it may
-- name an Obelus* group, so setup_highlights derives it after its own set() calls.
local function resolve_palette()
  local cc = (require("obelus.config").options.render or {}).colors or {}
  -- All blended from the live theme, with robust fallbacks (transparent themes,
  -- missing DiagnosticOk, etc.) and overridable via config.render.colors.
  local bg = color("Normal", "bg") or color("NormalFloat", "bg") or color("CursorLine", "bg") or 0x1e1e2e
  local fg = color("Normal", "fg") or 0xcdd6f4
  local accent = color(cc.you or "DiagnosticInfo", "fg") or color("Function", "fg") or 0x89b4fa
  local agentc = color(cc.agent or "DiagnosticOk", "fg")
    or color("DiagnosticHint", "fg")
    or color("String", "fg")
    or 0xa6e3a1
  local meta = color(cc.meta or "Comment", "fg") or 0x6c7086
  -- a distinct "chrome" accent for floats borders + the input box — neither the you
  -- nor the agent colour, so they read as the frame around the conversation. Sourced
  -- from a theme variable (Tokyo Night's purple keyword colour by default) so it
  -- adapts to any theme; override with render.colors.accent.
  local brand = color(cc.accent or "@keyword", "fg")
    or color("Keyword", "fg")
    or color("Statement", "fg")
    or color("Special", "fg")
    or 0xbb9af7
  -- @mention accent: deliberately NOT brand/you/agent — every obelus surface a
  -- mention can appear on is tinted with one of those (input box = brand, your
  -- turns = you, agent turns = agent), so any of them would blend in somewhere.
  -- The theme's warn orange collides with none of them; override with
  -- render.colors.mention.
  local mentionc = color(cc.mention or "DiagnosticWarn", "fg")
    or color("WarningMsg", "fg")
    or color("Number", "fg")
    or 0xe0af68
  -- Identity lives on the BAR + DIVIDER LINES (full colour); the bubble bg is a
  -- whisper-soft tint so blocks of colour don't encroach on each other. In
  -- `transparent` mode the bg is dropped entirely (NONE) — the code/editor shows
  -- through everywhere (floats AND in-buffer band/sidebar) and text stays crisp.
  local transparent = (require("obelus.config").options.render or {}).transparent == true
  local tint = cc.tint or 0.08
  -- NB: `cond and nil or x` is always x in Lua, so compute bgs with a real branch
  local band, reply, codeb, rcodeb
  if not transparent then
    band = blend(accent, bg, tint)
    reply = blend(agentc, bg, tint)
    codeb = blend(accent, bg, tint + 0.05)
    rcodeb = blend(agentc, bg, tint + 0.05)
  end
  -- neutral-bg dividers for the sidebar (drawn as virt_lines, so the tint can't
  -- bleed past the line into the neighbouring bubble)
  local rs = cc.rule or 0.75
  -- the reply/compose INPUT box: tinted with the DISTINCT brand colour (not you/agent)
  -- + a brand border/bar, so the place you type is unmistakable from the history
  local inbg = not transparent and blend(brand, bg, math.min(tint * 2.4, 0.26)) or nil
  return {
    bg = bg,
    fg = fg,
    accent = accent,
    agent = agentc,
    meta = meta,
    brand = brand,
    mention = mentionc,
    transparent = transparent,
    tint = tint,
    band = band,
    reply = reply,
    codeb = codeb,
    rcodeb = rcodeb,
    rule = rs,
    inbg = inbg,
  }
end

-- Additive export: the resolved theme palette (a fresh table per call; the same
-- values setup_highlights() paints with). Callers must not rely on Obelus* groups
-- being defined yet — this reads the theme directly.
function M.palette()
  return resolve_palette()
end

-- Additive export: the blend helper the palette is built with (fg over bg at alpha,
-- both 0xRRGGBB integers), so derived surfaces need no colour literals of their own.
M.blend = blend

-- The plain look of one chat view (api.open_chat{ look = "plain" }): the same
-- groups, with the same names, derived with no fill, in highlight namespaces
-- that the view sets on its windows (nvim_win_set_hl_ns). A group that is not
-- in them comes from the global ones. Obelus's own groups do not change.
M.PLAIN_NS = vim.api.nvim_create_namespace("obelus_chat_plain")
M.PLAIN_BOX_NS = vim.api.nvim_create_namespace("obelus_chat_plain_box") -- the reply box: also its window groups

-- the groups of palette `p` in namespace `ns`
local function define(ns, p)
  local bg, fg, accent, agentc, meta, brand, mentionc = p.bg, p.fg, p.accent, p.agent, p.meta, p.brand, p.mention
  local band, reply, codeb, rcodeb = p.band, p.reply, p.codeb, p.rcodeb
  local set = function(name, opts)
    vim.api.nvim_set_hl(ns, name, opts)
  end
  set("ObelusThreadBar", { fg = accent, bg = band })
  set("ObelusThreadBg", { bg = band })
  set("ObelusThreadHeader", { fg = accent, bg = band, bold = true })
  set("ObelusThreadText", { fg = fg, bg = band })
  set("ObelusThreadBold", { fg = fg, bg = band, bold = true })
  set("ObelusReplyBold", { fg = fg, bg = reply, bold = true })
  set("ObelusThreadMeta", { fg = meta, bg = band })
  set("ObelusThreadRule", { fg = accent, bg = band }) -- divider carries the colour
  set("ObelusThreadCode", { fg = accent, bg = codeb })
  set("ObelusReplyBar", { fg = agentc, bg = reply })
  set("ObelusReplyBg", { bg = reply })
  set("ObelusReplyHeader", { fg = agentc, bg = reply, bold = true })
  set("ObelusReplyText", { fg = fg, bg = reply })
  set("ObelusReplyMeta", { fg = meta, bg = reply })
  set("ObelusReplyCode", { fg = agentc, bg = rcodeb })
  set("ObelusReplyRule", { fg = agentc, bg = reply }) -- divider carries the colour
  -- inline span groups (builtin renderer only — md_chunks' S table): *italic* keeps
  -- the body fg on the bubble bg; ~~strike~~ and [links] are fg-only (no bg to gate
  -- in transparent mode); the code-block language label shares the code box bg so it
  -- reads as part of the code row, not a floating tag.
  set("ObelusThreadItalic", { fg = fg, bg = band, italic = true })
  set("ObelusReplyItalic", { fg = fg, bg = reply, italic = true })
  set("ObelusThreadStrike", { fg = meta, strikethrough = true })
  set("ObelusReplyStrike", { fg = meta, strikethrough = true })
  set("ObelusThreadLink", { fg = brand, underline = true })
  set("ObelusReplyLink", { fg = brand, underline = true })
  -- valid @mention spans (thread.lua's md_chunks post-pass): brand fg (same accent
  -- as links/tags) on the turn's own bubble bg — bg follows band/reply exactly like
  -- Bold above, so it drops to NONE in transparent mode too.
  set("ObelusThreadMention", { fg = mentionc, bg = band, bold = true })
  set("ObelusReplyMention", { fg = mentionc, bg = reply, bold = true })
  set("ObelusThreadCodeLabel", { fg = meta, bg = codeb })
  set("ObelusReplyCodeLabel", { fg = meta, bg = rcodeb })
  -- neutral-bg dividers for the sidebar (drawn as virt_lines, so the tint can't
  -- bleed past the line into the neighbouring bubble)
  local rs = p.rule
  set("ObelusThreadRuleN", { fg = blend(accent, bg, rs) })
  set("ObelusReplyRuleN", { fg = blend(agentc, bg, rs) })
  -- bar tick for divider rows: the bright bar colour with NO bg, so the left bar
  -- reads as one continuous line without painting a tinted square over the rule
  set("ObelusThreadBarN", { fg = accent })
  set("ObelusReplyBarN", { fg = agentc })
  -- fg-only headers (no bg), used in markview mode so markview owns the backgrounds
  set("ObelusThreadHeaderN", { fg = accent, bold = true })
  set("ObelusReplyHeaderN", { fg = agentc, bold = true })
  -- chrome (scroll hints / help lines): a neutral colour distinct from you/agent,
  -- no background box, so it doesn't read as a turn
  set("ObelusChrome", { fg = meta })
  -- the chrome accent (float borders): the distinct brand colour, no box
  set("ObelusBorder", { fg = brand })
  -- meta-conversation rows in the explorer (project thread / #tag threads): the
  -- brand accent + bold so they read as DESTINATIONS, not as the grey chrome
  -- (counts/hints) they used to blend into
  set("ObelusMetaThread", { fg = brand, bold = true })
  -- tag chip: ONE treatment everywhere — the bright brand colour straight from
  -- the theme, bold, NO box (a tinted pill read as muddy and clashed with the
  -- bubbles). Bold + the hue shift is what separates it from inline code, which
  -- is never bold; identical in transparent and opaque modes by construction.
  set("ObelusThreadTag", { fg = brand, bold = true })
  -- explorer/list tag badge: the same tag typography (bold brand + #)
  set("ObelusTagBadge", { fg = brand, bold = true })
  -- the reply/compose INPUT box: tinted with the DISTINCT brand colour (not you/agent)
  -- + a brand border/bar, so the place you type is unmistakable from the history
  local inbg = p.inbg
  set("ObelusInput", { fg = fg, bg = inbg })
  set("ObelusInputBorder", { fg = brand, bg = inbg, bold = true })
  set("ObelusInputBar", { fg = brand, bg = inbg }) -- the input's left statuscolumn bar
  set("ObelusInputHeader", { fg = brand, bg = inbg, bold = true }) -- the "reply"/"you" title
  -- live VALID @mention highlight in an input buffer (mention.lua's rescan_mentions):
  -- mention accent fg only, no bg — the input box's own bg (inbg above) shows
  -- through, and its chrome is BRAND-tinted, which is exactly why the mention
  -- accent is a different colour (see mentionc above)
  set("ObelusMention", { fg = mentionc, bold = true })
end

function M.setup_highlights()
  local cc = (require("obelus.config").options.render or {}).colors or {}
  local p = resolve_palette()
  local bg, brand = p.bg, p.brand
  define(0, p)
  -- the plain look of a chat view: the same palette, no fill (as render.transparent)
  local plain = vim.deepcopy(p)
  plain.band, plain.reply, plain.codeb, plain.rcodeb, plain.inbg = nil, nil, nil, nil, nil
  define(M.PLAIN_NS, plain)
  define(M.PLAIN_BOX_NS, plain)
  -- Visual-selection inside the chat windows (remapped per-window via chat_winhl —
  -- Visual elsewhere is untouched). The theme's Visual usually sits at nearly the
  -- SAME luminance as obelus's tinted bubbles and recessed code boxes, so a
  -- selection in a chat read as "the background got faintly lighter". Default
  -- (colors.selection = nil): derive a contrast-BOOSTED Visual — lift the theme's
  -- Visual bg in the OPPOSITE direction of the code-box recess (lighten on dark
  -- themes, darken on light) with a hint of the brand accent so it reads as
  -- intentional. Overrides: colors.selection = 0xRRGGBB | "<hl group>" (use
  -- "Visual" itself to get the raw theme behavior back).
  local sbg
  if cc.selection ~= nil then
    sbg = type(cc.selection) == "number" and cc.selection or color(cc.selection, "bg")
  else
    local vbase = color("Visual", "bg") or blend(brand, bg, 0.3)
    local lift = (select(1, channels(bg)) + select(2, channels(bg)) + select(3, channels(bg))) < 384 and 0xffffff
      or 0x000000
    sbg = blend(lift, blend(brand, vbase, 0.3), 0.16)
  end
  vim.api.nvim_set_hl(0, "ObelusVisual", { bg = sbg })
end

-- markview harmonization ---------------------------------------------------
-- markview computes every code/heading/inline background from the editor's Normal
-- bg, so on obelus's tinted float those boxes clash. We define Obelus_Markview*
-- twins whose BG is blended from obelus's float tint (keeping markview's tuned FG),
-- then remap the bg-bearing Markview* groups to them PER-WINDOW via 'winhighlight'
-- (verified to retarget extmark hl_groups — including @-prefixed treesitter capture
-- names like @punctuation.special.markdown; winhighlight's {hl-from} is just a
-- highlight-group NAME, nvim never special-cases the string shape) — so only
-- obelus's float/sidebar is affected and global markview rendering elsewhere (the
-- user's own markdown buffers, with their own personal markview config) is
-- untouched. This ALSO makes obelus independent of two global repairs some users'
-- dotfiles apply for a bare `markview.setup({})` install: (1) stripping bg from
-- Markview{Code,CodeInfo,InlineCode,Heading0-6,Icon0-6} on transparent setups —
-- every one of those groups is already remapped to a twin below whose bg is nil in
-- transparent mode, so obelus never needed that global strip; (2) pinning
-- @punctuation.special.markdown's fg — markview falls back to that exact group for
-- a table's border glyphs when the window is wrapped at render time, and some
-- colorschemes never define it (or its `@markup.raw`/`@markup.link.label...`
-- cousins used by inline-code/hyperlink fg), leaving those groups with NEITHER fg
-- nor bg (invisible). obelus's own render is never actually wrapped while markview
-- draws (mv_render_scoped forces wrap off for the whole synchronous render call, so
-- @punctuation.special.markdown's degraded path is structurally unreachable here),
-- but it — and the other themes-can-leave-this-undefined groups below — get a twin
-- with a themed fallback fg anyway, both as defense-in-depth and because the SAME
-- undefined-@-group failure mode is real for MarkviewInlineCode/MarkviewHyperlink
-- (their fg sources have no internal fallback in markview itself).

-- (re)define the Obelus_Markview* twins from the live obelus tint + markview FGs.
function M.markview_harmonize()
  -- blend the code/inline/box backgrounds from the NEUTRAL editor bg (not the you-tint
  -- bubble bg) with a SMALL lift, so a box sits subtly on EITHER the you or the agent
  -- bubble without a visible edge or a clashing hue (the bubbles alternate colour but
  -- the per-window markview remap can only be one colour).
  -- render.transparent is the ONE switch for dropping these backgrounds (an
  -- explicit bg on a truly transparent terminal reads as an opaque rectangle —
  -- set transparent = true there). A theme leaving Normal's bg unset does NOT
  -- imply that anymore: the old `or nbg == nil` auto-detect silently stripped
  -- the code boxes for users whose COLORSCHEME is bg-less but whose obelus
  -- config says transparent = false — the bubbles honored the flag while the
  -- code boxes vanished ("the background gets removed"). One flag, everywhere;
  -- the blend base falls back to NormalFloat / a fixed dark when Normal has none.
  local nbg = color("Normal", "bg")
  local transparent = (require("obelus.config").options.render or {}).transparent == true
  local base = nbg or color("NormalFloat", "bg") or 0x1e1e2e
  local r, g, b = channels(base)
  -- RECESS code: darken on dark themes (toward black), lighten on light themes — so a
  -- code box reads as "set into" the bubble (like most editors render fenced code),
  -- not a lighter patch. Blended from the neutral bg so it sits on either bubble.
  local sink = (r + g + b) < 384 and 0x000000 or 0xffffff
  -- code-block bg (render.colors.code):
  --   nil (default) — SEAMLESS: exactly the agent bubble's bg (code lives in
  --                   agent turns; the label already matches it), so the block
  --                   melts into the bubble instead of sitting as a darker,
  --                   off-hue rectangle (visible on bg-less themes especially)
  --   true          — the old recessed box, blended toward black/white
  --   <hl>/<0xRRGGBB> — an explicit background
  local recessed = blend(sink, base, 0.22)
  local ccode = ((require("obelus.config").options.render or {}).colors or {}).code
  local code_bg
  if transparent then
    code_bg = nil
  elseif ccode == true then
    code_bg = recessed
  elseif type(ccode) == "number" then
    code_bg = ccode
  elseif type(ccode) == "string" then
    code_bg = color(ccode, "bg")
  else
    code_bg = color("ObelusReplyBg", "bg") or recessed
  end
  local inline_bg = not transparent and blend(sink, base, 0.16) or nil
  -- heading strips / palette bands: SEAMLESS like the code boxes — the agent
  -- bubble's own bg (identical by construction), not a neutral-base blend that
  -- lands off-hue on bg-less themes. Headings stay distinct via their palette
  -- fgs + icons; the strip itself melts into the bubble.
  local box_bg = not transparent and (color("ObelusReplyBg", "bg") or blend(sink, base, 0.08)) or nil
  local function set(name, opts)
    vim.api.nvim_set_hl(0, name, opts)
  end
  -- meta/border fallback fg chain shared by every twin below whose markview source
  -- can end up genuinely undefined on some theme (no @markup.*/@punctuation.* capture
  -- set): the group's own live fg if the theme DOES define it, else a neutral but
  -- always-visible colour. Only ever shows through characters with no more specific
  -- (e.g. per-token injected-language) highlighting on top of it — never overrides
  -- real syntax colour, just prevents "no fg and no bg at all".
  local meta_fallback = color("Comment", "fg") or 0x6c7086
  -- BG-ONLY, deliberately: this is markview's whole code-block REGION highlight.
  -- Giving it ANY fallback fg paints EVERY token in every fence that colour —
  -- the treesitter injection colours underneath never show through (a shipped
  -- regression: "all my code blocks are grey"). Token fgs come from the markdown
  -- TS highlighter; this group only supplies the recessed box. `fg` passes
  -- through ONLY if markview's own group defines one (it normally doesn't).
  set("Obelus_MarkviewCode", { bg = code_bg, fg = color("MarkviewCode", "fg") })
  set("Obelus_MarkviewCodeInfo", { bg = code_bg, fg = color("Comment", "fg") })
  set("Obelus_MarkviewCodeFg", { fg = code_bg }) -- the code box border; fg must equal code bg (nil = none)
  -- the code-block language LABEL (transparent mode uses this via code_blocks.label_hl). Give it the
  -- AGENT bubble bg (code blocks live in agent turns) so the right-aligned label blends with the
  -- bubble instead of a see-through hole; opaque mode isn't routed here (keeps the coloured label).
  set("Obelus_MarkviewCodeLabel", {
    bg = color("ObelusReplyBg", "bg") or code_bg,
    fg = color("MarkviewCodeInfo", "fg") or color("Comment", "fg"),
  })
  -- inline `code`: DEFAULT to no background so it inherits the per-turn bubble tint (a fixed
  -- recessed box reads as a dark hole that doesn't match the alternating bubble bg). A knob
  -- restores a box: render.colors.inline_code = true (recessed) | <0xRRGGBB> | <hl group name>.
  local ic = ((require("obelus.config").options.render or {}).colors or {}).inline_code
  -- markview's OWN MarkviewInlineCode fg is sourced from `@markup.raw` with NO
  -- internal fallback (unlike its palette-driven groups, which always have a
  -- hardcoded hex fallback baked into markview itself) — a theme that never sets
  -- `@markup.raw` leaves inline code with no fg at all; fall back to String (most
  -- themes colour inline code like a literal) then the shared meta chain.
  local icfg = color("MarkviewInlineCode", "fg") or color("@markup.raw", "fg") or color("String", "fg") or meta_fallback
  local ibg
  if ic == true then
    ibg = inline_bg
  elseif type(ic) == "number" then
    ibg = ic
  elseif type(ic) == "string" then
    ibg = color(ic, "bg")
  end
  set("Obelus_MarkviewInlineCode", { bg = ibg, fg = icfg })
  for i = 0, 6 do
    set("Obelus_MarkviewIcon" .. i, { bg = code_bg, fg = color("MarkviewPalette" .. i .. "Fg", "fg") })
  end
  for i = 1, 6 do
    set("Obelus_MarkviewHeading" .. i, { bg = box_bg, fg = color("MarkviewPalette" .. i .. "Fg", "fg") })
  end
  for i = 0, 7 do
    set("Obelus_MarkviewPalette" .. i, { bg = box_bg, fg = color("MarkviewPalette" .. i .. "Fg", "fg") })
    set("Obelus_MarkviewPalette" .. i .. "Bg", { bg = box_bg })
  end
  -- #tags (markdown_inline `tags` renders via MarkviewPalette7, remapped to this
  -- group per chat window): the same treatment as the builtin renderer's
  -- ObelusThreadTag — the bright brand colour straight from the theme, bold, no
  -- box. In markview mode obelus deliberately does NOT overlay its own chip seg
  -- (markview conceals the '#' and wins the highlight tie — see
  -- panel._rows_to_chat); this group IS the chip there.
  local cc = (require("obelus.config").options.render or {}).colors or {}
  local brand = color(cc.accent or "@keyword", "fg")
    or color("Keyword", "fg")
    or color("Statement", "fg")
    or color("Special", "fg")
    or 0xbb9af7
  set("Obelus_MarkviewPalette7", { fg = brand, bold = true })
  -- a plain `>` blockquote border: mute it (Comment colour) so it doesn't read as a
  -- second clashing vertical bar inside the bubble next to the turn's accent bar
  set("Obelus_MarkviewBlockQuoteDefault", { fg = color("Comment", "fg") or 0x6c7086 })
  -- the horizontal-rule gap glyph: markview's OWN default hr config hardcodes
  -- "MarkviewIcon3Fg" for it, but markview never actually DEFINES that group (it's
  -- absent from markview's own highlights.lua) — every `---` is invisible-by-default
  -- on a vanilla install, no colorscheme quirk required. Fall back through the same
  -- palette index (Icon3/Palette3 groups ARE always defined — see the Icon0-6 loop
  -- above) so the glyph stays in the same colour family as the rest of the palette.
  set("Obelus_MarkviewIcon3Fg", {
    fg = color("MarkviewIcon3Fg", "fg") or color("MarkviewPalette3Fg", "fg") or meta_fallback,
  })
  -- markdown links/images/footnotes: markview's OWN MarkviewHyperlink fg is sourced
  -- from `@markup.link.label.markdown_inline` with no internal fallback (same class
  -- of gap as inline code above) — fall back to the standard `Underlined` group
  -- (virtually every colorscheme sets it; it's the semantically-right family for a
  -- link) before the shared meta chain.
  set("Obelus_MarkviewHyperlink", {
    fg = color("MarkviewHyperlink", "fg") or color("@markup.link.label.markdown_inline", "fg") or color(
      "Underlined",
      "fg"
    ) or meta_fallback,
  })
  -- @punctuation.special.markdown: markview's OWN degraded-table-border fallback hl
  -- (used when a table renders in a WRAPPED window — see markview_winhl's remap
  -- comment). obelus's scoped render always forces wrap off for the render call, so
  -- this path is structurally unreachable today; twinned anyway as defense-in-depth
  -- (a future render call site that doesn't wrap-bracket, or a markview internal
  -- change, would otherwise silently regress to an undefined/invisible border) and
  -- because it's the exact failure mode this whole hardening pass targets.
  set("Obelus_MarkviewPunctuationSpecial", {
    fg = color("@punctuation.special.markdown", "fg") or color("@punctuation.special", "fg") or color(
      "Delimiter",
      "fg"
    ) or meta_fallback,
  })
end

-- per-window winhighlight remap string retargeting markview's bg-bearing groups
-- to their Obelus_* twins (apply to the obelus chat float/sidebar window only).
function M.markview_winhl()
  local p = {
    "MarkviewCode:Obelus_MarkviewCode",
    "MarkviewCodeInfo:Obelus_MarkviewCodeInfo",
    "MarkviewCodeFg:Obelus_MarkviewCodeFg",
    "MarkviewInlineCode:Obelus_MarkviewInlineCode",
    "MarkviewBlockQuoteDefault:Obelus_MarkviewBlockQuoteDefault",
    "MarkviewIcon3Fg:Obelus_MarkviewIcon3Fg", -- hr gap glyph (never defined by markview itself)
    "MarkviewHyperlink:Obelus_MarkviewHyperlink", -- links/images/footnotes
    -- markview's degraded (wrapped-window) table-border fallback hl — an ordinary
    -- highlight group despite the @-prefixed treesitter-capture-style name; 'winhighlight'
    -- remaps it exactly like any other {hl-from} (verified empirically: an extmark
    -- referencing this exact group name resolves through the window's winhighlight
    -- the same way a plain "MarkviewCode"-style name does — same before/after
    -- attribute-id delta, same scoping to the one window).
    "@punctuation.special.markdown:Obelus_MarkviewPunctuationSpecial",
  }
  for i = 0, 6 do
    p[#p + 1] = ("MarkviewIcon%d:Obelus_MarkviewIcon%d"):format(i, i)
  end
  for i = 1, 6 do
    p[#p + 1] = ("MarkviewHeading%d:Obelus_MarkviewHeading%d"):format(i, i)
  end
  for i = 0, 7 do
    p[#p + 1] = ("MarkviewPalette%d:Obelus_MarkviewPalette%d"):format(i, i)
    p[#p + 1] = ("MarkviewPalette%dBg:Obelus_MarkviewPalette%dBg"):format(i, i)
  end
  return table.concat(p, ",")
end

-- render-markdown harmonization ---------------------------------------------
-- The render-markdown.nvim twin of markview_harmonize above: the plugin defines
-- its RenderMarkdown* groups as default-links to editor groups (Code → ColorColumn,
-- H1Bg → DiffText, TableHead → @markup.heading, … — see its core/colors.lua), which
-- clash with obelus's tinted bubbles exactly the way markview's Normal-derived
-- boxes did. Same cure: Obelus_RenderMd* twins blended from the live obelus tint
-- (SAME recipes as markview_harmonize — seamless code bg = agent bubble bg by
-- default, recess knobs honored, every bg nil under render.transparent), remapped
-- per-window via render_md_winhl below so the user's own markdown buffers keep
-- their global render-markdown colours untouched.
--
-- The bg-derivation block is DELIBERATELY duplicated from markview_harmonize, not
-- factored out — same precedent as fit_table_cells' fence walk: markview's pinned
-- blends must not be disturbable by a shared-helper change made for this renderer
-- (and vice versa). Keep the two recipes in sync BY HAND when one changes.
--
-- One derived-group wrinkle markview doesn't have: render-markdown BAKES colours
-- into generated groups at mark time (core/colors.lua's bg_as_fg — the code-block
-- language strip's '█' fill uses RenderMarkdown_RenderMarkdownCodeBorder_bg_as_fg,
-- whose fg is the GLOBAL CodeBorder bg). The generated NAME is deterministic
-- (prefix .. "_" .. source .. "_bg_as_fg"), so it's remapped per-window like any
-- other group — to a twin whose fg is obelus's own code bg (the exact trick
-- Obelus_MarkviewCodeFg uses for markview's code border).

-- (re)define the Obelus_RenderMd* twins from the live obelus tint + plugin FGs.
function M.render_md_harmonize()
  -- blend base + transparent gating: byte-for-byte the markview_harmonize recipe
  -- (see its doc comment for the WHY of every branch; duplication is deliberate).
  local nbg = color("Normal", "bg")
  local transparent = (require("obelus.config").options.render or {}).transparent == true
  local base = nbg or color("NormalFloat", "bg") or 0x1e1e2e
  local r, g, b = channels(base)
  local sink = (r + g + b) < 384 and 0x000000 or 0xffffff
  local recessed = blend(sink, base, 0.22)
  local ccode = ((require("obelus.config").options.render or {}).colors or {}).code
  local code_bg
  if transparent then
    code_bg = nil
  elseif ccode == true then
    code_bg = recessed
  elseif type(ccode) == "number" then
    code_bg = ccode
  elseif type(ccode) == "string" then
    code_bg = color(ccode, "bg")
  else
    code_bg = color("ObelusReplyBg", "bg") or recessed
  end
  local inline_bg = not transparent and blend(sink, base, 0.16) or nil
  local box_bg = not transparent and (color("ObelusReplyBg", "bg") or blend(sink, base, 0.08)) or nil
  local function set(name, opts)
    vim.api.nvim_set_hl(0, name, opts)
  end
  local meta_fallback = color("Comment", "fg") or 0x6c7086
  -- BG-ONLY, same rule as Obelus_MarkviewCode: this is the whole code-block REGION
  -- highlight (hl_eol real-line bg). A fallback fg here would wash every fence
  -- token grey; the treesitter injections own the token colours.
  set("Obelus_RenderMdCode", { bg = code_bg, fg = color("RenderMarkdownCode", "fg") })
  set("Obelus_RenderMdCodeInfo", { bg = code_bg, fg = color("Comment", "fg") })
  -- the language-strip row bg (highlight_border) + its bg_as_fg '█' fill glyphs —
  -- fg must equal the strip bg so the fill melts into it (nil = none, transparent)
  set("Obelus_RenderMdCodeBorder", { bg = code_bg })
  set("Obelus_RenderMdCodeBorderFg", { fg = code_bg })
  -- language-name fallback fg (RenderMarkdownCodeFallback links to Normal; a test/
  -- lazy env where the plugin's colors.init never ran leaves it undefined → invisible)
  set(
    "Obelus_RenderMdCodeFallback",
    { fg = color("RenderMarkdownCodeFallback", "fg") or color("Normal", "fg") or meta_fallback }
  )
  -- inline `code`: same knob + fg fallback chain as Obelus_MarkviewInlineCode —
  -- RenderMarkdownCodeInline links through RenderMarkdownCode to ColorColumn, whose
  -- bg is exactly the clashing box the knob's default (no bg) avoids
  local ic = ((require("obelus.config").options.render or {}).colors or {}).inline_code
  local icfg = color("RenderMarkdownCodeInline", "fg")
    or color("@markup.raw", "fg")
    or color("String", "fg")
    or meta_fallback
  local ibg
  if ic == true then
    ibg = inline_bg
  elseif type(ic) == "number" then
    ibg = ic
  elseif type(ic) == "string" then
    ibg = color(ic, "bg")
  end
  set("Obelus_RenderMdCodeInline", { bg = ibg, fg = icfg })
  -- inline-code EDGE decorations (a user's global inline_left/right/inline_pad
  -- config) colour themselves via the derived bg_as_fg group that bakes the
  -- GLOBAL CodeInline bg — twin fg = the harmonized inline bg instead, nil-gated
  -- exactly like the box it frames (boxless default / transparent → no fg, so
  -- the edges melt away with the box)
  set("Obelus_RenderMdCodeInlineFg", { fg = ibg })
  -- headings: fg from the plugin's own group (→ @markup.heading.N.markdown) with a
  -- themed fallback; the strip bg is the seamless agent-bubble box_bg. The HnBg
  -- groups default-link to Diff*/Visual — the single worst bubble clash — so their
  -- twins carry ONLY box_bg (fg rides the companion Hn group in the plugin's marks).
  for i = 1, 6 do
    local hfg = color("RenderMarkdownH" .. i, "fg")
      or color("@markup.heading." .. i .. ".markdown", "fg")
      or color("@markup.heading", "fg")
      or color("Title", "fg")
      or meta_fallback
    set("Obelus_RenderMdH" .. i, { bg = box_bg, fg = hfg })
    set("Obelus_RenderMdH" .. i .. "Bg", { bg = box_bg })
  end
  -- user-global heading borders (heading.border=true) fill their ▄/▀ rows via the
  -- derived RenderMarkdown_RenderMarkdownH<n>Bg_bg_as_fg groups (baked global
  -- Diff* bgs): ONE twin serves all six levels — obelus's harmonized heading
  -- strips share the single box_bg — with the same transparent nil-gating
  set("Obelus_RenderMdHeadBorderFg", { fg = box_bg })
  -- table borders/pads are OVERLAY virt_text in these two groups (head = header
  -- rows + delimiter + top border, row = everything else): fg-only with the same
  -- defined-fg insurance as Obelus_MarkviewPunctuationSpecial
  set("Obelus_RenderMdTableHead", {
    fg = color("RenderMarkdownTableHead", "fg")
      or color("@markup.heading", "fg")
      or color("Title", "fg")
      or meta_fallback,
  })
  set("Obelus_RenderMdTableRow", {
    fg = color("RenderMarkdownTableRow", "fg") or color("Normal", "fg") or meta_fallback,
  })
  -- bullets + ordered "1." markers are OVERLAY virt_text: a fg-only group
  -- shows the WINDOW bg through (a dark box on the tinted bubble) — carry the
  -- same seamless box_bg the heading strips use (nil under transparent)
  set("Obelus_RenderMdBullet", {
    bg = box_bg,
    fg = color("RenderMarkdownBullet", "fg") or color("Normal", "fg") or meta_fallback,
  })
  -- '▋' blockquote bar: muted like Obelus_MarkviewBlockQuoteDefault, one colour for
  -- every nesting level (Quote1-6 all remap here — a rainbow of bars inside a tinted
  -- bubble reads as noise next to the turn's own accent bar)
  set("Obelus_RenderMdQuote", { fg = color("Comment", "fg") or 0x6c7086 })
  -- '─' thematic break: LineNr-ish like the plugin's own default, themed fallback
  set("Obelus_RenderMdDash", { fg = color("RenderMarkdownDash", "fg") or color("LineNr", "fg") or meta_fallback })
  -- links/wiki-links: same Underlined-family fallback chain as Obelus_MarkviewHyperlink
  local link_fg = color("RenderMarkdownLink", "fg")
    or color("@markup.link.label.markdown_inline", "fg")
    or color("Underlined", "fg")
    or meta_fallback
  set("Obelus_RenderMdLink", { fg = link_fg })
  set("Obelus_RenderMdLinkTitle", { fg = color("RenderMarkdownLinkTitle", "fg") or link_fg })
  -- checkboxes: the plugin's sources are @markup.list.* captures many themes never
  -- define — the Diagnostic fallbacks keep ☐/☑ visible AND semantically coloured
  set("Obelus_RenderMdUnchecked", {
    fg = color("RenderMarkdownUnchecked", "fg") or color("@markup.list.unchecked", "fg") or meta_fallback,
  })
  set("Obelus_RenderMdChecked", {
    fg = color("RenderMarkdownChecked", "fg")
      or color("@markup.list.checked", "fg")
      or color("DiagnosticOk", "fg")
      or meta_fallback,
  })
end

-- per-window winhighlight remap string retargeting render-markdown's bg-bearing
-- (and undefined-fg-prone) groups to their Obelus_* twins — the render_md
-- counterpart of markview_winhl, applied to obelus chat windows only.
function M.render_md_winhl()
  local p = {
    "RenderMarkdownCode:Obelus_RenderMdCode",
    "RenderMarkdownCodeInfo:Obelus_RenderMdCodeInfo",
    "RenderMarkdownCodeBorder:Obelus_RenderMdCodeBorder",
    -- the DERIVED bg_as_fg group render-markdown generates for the language-strip
    -- fill ('█' glyphs whose fg is the GLOBAL CodeBorder bg, baked at mark time) —
    -- deterministic name, remapped like any other group; see render_md_harmonize
    "RenderMarkdown_RenderMarkdownCodeBorder_bg_as_fg:Obelus_RenderMdCodeBorderFg",
    -- ...and its siblings for elements only a USER-GLOBAL config lights up
    -- (inline-code edge icons/pads, heading borders): without the remap their
    -- baked global bgs paint through as fgs inside the harmonized bubbles
    "RenderMarkdown_RenderMarkdownCodeInline_bg_as_fg:Obelus_RenderMdCodeInlineFg",
    "RenderMarkdownCodeFallback:Obelus_RenderMdCodeFallback",
    "RenderMarkdownCodeInline:Obelus_RenderMdCodeInline",
    "RenderMarkdownInlineHighlight:Obelus_RenderMdCodeInline", -- ==text== links to CodeInline anyway
    "RenderMarkdownTableHead:Obelus_RenderMdTableHead",
    "RenderMarkdownTableRow:Obelus_RenderMdTableRow",
    "RenderMarkdownBullet:Obelus_RenderMdBullet",
    "RenderMarkdownQuote:Obelus_RenderMdQuote",
    "RenderMarkdownDash:Obelus_RenderMdDash",
    "RenderMarkdownLink:Obelus_RenderMdLink",
    "RenderMarkdownLinkTitle:Obelus_RenderMdLinkTitle",
    "RenderMarkdownWikiLink:Obelus_RenderMdLink",
    "RenderMarkdownUnchecked:Obelus_RenderMdUnchecked",
    "RenderMarkdownChecked:Obelus_RenderMdChecked",
  }
  for i = 1, 6 do
    p[#p + 1] = ("RenderMarkdownH%d:Obelus_RenderMdH%d"):format(i, i)
    p[#p + 1] = ("RenderMarkdownH%dBg:Obelus_RenderMdH%dBg"):format(i, i)
    p[#p + 1] = ("RenderMarkdown_RenderMarkdownH%dBg_bg_as_fg:Obelus_RenderMdHeadBorderFg"):format(i)
    p[#p + 1] = ("RenderMarkdownQuote%d:Obelus_RenderMdQuote"):format(i)
  end
  return table.concat(p, ",")
end

-- text helpers -------------------------------------------------------------

-- Incremental width tracking (was O(len²): re-measure the whole accumulated line
-- with vim.fn.strdisplaywidth on every word). `curw` is the running display width
-- of `cur`; each word's width is measured once and added/compared directly. A
-- single word wider than `width` still goes out alone on its own row (cur == ""
-- always accepts the candidate, same as before).
local function wrap(text, width)
  local out = {}
  for _, para in ipairs(vim.split(text or "", "\n", { plain = true })) do
    if para == "" then
      out[#out + 1] = ""
    else
      local cur, curw = "", 0
      for word in para:gmatch("%S+") do
        local ww = vim.fn.strdisplaywidth(word)
        if cur == "" then
          cur, curw = word, ww
        elseif curw + 1 + ww > width then
          out[#out + 1] = cur
          cur, curw = word, ww
        else
          cur = cur .. " " .. word
          curw = curw + 1 + ww
        end
      end
      if cur ~= "" then
        out[#out + 1] = cur
      end
    end
  end
  return out
end

-- A Markdown inline link, read as CommonMark reads one: [title](destination
-- "optional title"). The title may hold balanced brackets and backslash escapes
-- (\]); the destination is <…> (spaces allowed) or a run with no spaces whose
-- parentheses balance, with backslash escapes (\)); after it, optional space
-- and a title in "…", '…' or (…). Anything else is no link, and its text shows
-- as it is. Returns from, to, the title shown, the address (escapes removed)
-- and the raw destination, or nil.
local PUNCT = "[!-/:-@[-`{-~]" -- ASCII punctuation: what a backslash escapes

local function unescape(text)
  return (text:gsub("\\(" .. PUNCT .. ")", "%1"))
end

-- The named character references an address decodes: HTML's most common ones.
-- An unknown name stays as written (as CommonMark keeps one it does not know).
local ENTITIES = {
  amp = "&",
  lt = "<",
  gt = ">",
  quot = '"',
  apos = "'",
  nbsp = "\194\160",
  copy = "©",
  reg = "®",
  trade = "™",
  hellip = "…",
  ndash = "–",
  mdash = "—",
  lsquo = "‘",
  rsquo = "’",
  ldquo = "“",
  rdquo = "”",
  laquo = "«",
  raquo = "»",
  middot = "·",
  bull = "•",
  deg = "°",
  euro = "€",
  pound = "£",
  yen = "¥",
  sect = "§",
  para = "¶",
  times = "×",
  divide = "÷",
  plusmn = "±",
}

-- One character reference as CommonMark reads it (&name; &#123; &#x7B;), or nil.
local function char_ref(ref)
  local num = ref:match("^#(%d+)$")
  local hex = ref:match("^#[xX](%x+)$")
  if (num and #num <= 7) or (hex and #hex <= 6) then
    local cp = tonumber(num or hex, num and 10 or 16)
    if cp == 0 or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) then
      cp = 0xFFFD
    end
    return vim.fn.nr2char(cp, 1)
  end
  return ENTITIES[ref]
end

-- An address as CommonMark reads its destination: backslash escapes of ASCII
-- punctuation and character references (&amp; &#38; &#x26;) decoded, in one
-- pass, so "\&amp;" stays "&amp;".
local function decode_dest(text)
  local out, i, n = {}, 1, #text
  while i <= n do
    local ch = text:sub(i, i)
    local nxt = text:sub(i + 1, i + 1)
    if ch == "\\" and nxt:match(PUNCT) then
      out[#out + 1], i = nxt, i + 2
    else
      local ref = ch == "&" and text:match("^&(#?[%w]+);", i)
      local dec = ref and char_ref(ref)
      if dec then
        out[#out + 1], i = dec, i + #ref + 2
      else
        out[#out + 1], i = ch, i + 1
      end
    end
  end
  return table.concat(out)
end

local function link_at(line, s)
  local n, i, depth = #line, s + 1, 1
  while i <= n do -- the title, to its "]"
    local ch = line:sub(i, i)
    if ch == "\\" then
      i = i + 1
    elseif ch == "[" then
      depth = depth + 1
    elseif ch == "]" then
      depth = depth - 1
      if depth == 0 then
        break
      end
    end
    i = i + 1
  end
  if i > n or i == s + 1 or line:sub(i + 1, i + 1) ~= "(" then
    return nil
  end
  local title = line:sub(s + 1, i - 1)
  local open = i + 1
  i = open + 1
  i = line:find("[^ \t]", i) or n + 1
  local url
  if line:sub(i, i) == "<" then
    local j = i + 1
    while j <= n and line:sub(j, j) ~= ">" do
      local ch = line:sub(j, j)
      if ch == "<" then
        return nil
      end
      j = j + (ch == "\\" and 2 or 1)
    end
    if j > n then
      return nil
    end
    url, i = line:sub(i + 1, j - 1), j + 1
  else
    local j, par = i, 0
    while j <= n do
      local ch = line:sub(j, j)
      if ch == "\\" and line:sub(j + 1, j + 1):match(PUNCT) then
        j = j + 1
      elseif ch:match("[%s%c]") then
        break
      elseif ch == "(" then
        par = par + 1
      elseif ch == ")" then
        if par == 0 then
          break
        end
        par = par - 1
      end
      j = j + 1
    end
    if par ~= 0 then
      return nil
    end
    url, i = line:sub(i, j - 1), j
  end
  local k = line:find("[^ \t]", i) or n + 1
  local q = line:sub(k, k)
  if k > i and (q == '"' or q == "'" or q == "(") then -- a title after the address
    local close = q == "(" and ")" or q
    local j = k + 1
    while j <= n and line:sub(j, j) ~= close do
      if q == "(" and line:sub(j, j) == "(" then
        return nil
      end
      j = j + (line:sub(j, j) == "\\" and 2 or 1)
    end
    if j > n then
      return nil
    end
    k = line:find("[^ \t]", j + 1) or n + 1
  end
  if line:sub(k, k) ~= ")" then
    return nil
  end
  url = decode_dest(url)
  if url == "" then
    return nil
  end
  return s, k, unescape(title), url, line:sub(open + 1, k - 1)
end

-- The first link in line at or after pos (see link_at).
local function find_link(line, pos)
  local s = line:find("[", pos, true)
  while s do
    if line:sub(s - 1, s - 1) ~= "\\" or line:sub(s - 2, s - 2) == "\\" then
      local a, b, title, url, dest = link_at(line, s)
      if a then
        return a, b, title, url, dest
      end
    end
    s = line:find("[", s + 1, true)
  end
end

-- light inline markdown: `code`, **bold**, *italic*, ~~strike~~, and [text](url)
-- links — markers stripped, styled spans returned as { text, hl } chunks. One
-- earliest-match scan per position: every span pattern is probed (in a fixed
-- order — code, bold, italic, strike, link) and the SMALLEST start position wins;
-- a tie goes to whichever was probed earlier in that order, which is what makes
-- **bold** win over the *italic* pattern spuriously matching one character in (the
-- italic scan alone would read "**bold**" as "*bold*" starting at its second `*`).
-- *italic* additionally requires a non-space, non-`*` character touching each
-- delimiter — this is what keeps a spaced-out "2 * 3 = 6" from ever opening a span.
-- Links render as TEXT ONLY, styled with S.link — the URL is dropped from the
-- RENDERED copy (same as markview's conceal); the stored turn text keeps it. A
-- link's chunk carries it as `link = { url, dest }` (a chat view's `gx` and copy):
-- `dest` is what stood between the parentheses, `url` the address in it (see
-- link_at). The parentheses may nest once balanced, as in an address that ends
-- in "(disambiguation)".
-- S = { code, bold, italic, strike, link } highlight group names; `base` is the
-- surrounding text's hl (unstyled runs, and any style's fallback if unset in S).
local function md_chunks(line, base, S)
  S = S or {}
  local out, pos, n = {}, 1, #line
  while pos <= n do
    local best -- { s, e, hl, text, url?, span? }
    local function consider(s, e, hl, text, url, span)
      if s and (not best or s < best.s) then
        best = { s = s, e = e, hl = hl, text = text, url = url, span = span }
      end
    end
    local cs, ce = line:find("`[^`]+`", pos) -- `code`
    consider(cs, ce, S.code or base, cs and line:sub(cs + 1, ce - 1))
    local bs, be = line:find("%*%*[^*]+%*%*", pos) -- **bold**
    consider(bs, be, S.bold or base, bs and line:sub(bs + 2, be - 2), nil, true)
    local is1, ie1 = line:find("%*[^%s*]%*", pos) -- *x* (1-char content)
    local is2, ie2 = line:find("%*[^%s*][^*]-[^%s*]%*", pos) -- *xy...z* (2+-char content)
    local is, ie = is1, ie1
    if is2 and (not is or is2 < is) then
      is, ie = is2, ie2
    end
    consider(is, ie, S.italic or base, is and line:sub(is + 1, ie - 1), nil, true)
    local ss, se = line:find("~~[^~]+~~", pos) -- ~~strike~~
    consider(ss, se, S.strike or base, ss and line:sub(ss + 2, se - 2), nil, true)
    local lks, lke, ltext, lurl, ldest = find_link(line, pos) -- [text](url)
    if lks then
      consider(lks, lke, S.link or base, ltext, { url = lurl, dest = ldest })
    end

    if not best then
      out[#out + 1] = { line:sub(pos), base }
      break
    end
    if best.s > pos then
      out[#out + 1] = { line:sub(pos, best.s - 1), base }
    end
    if best.span and #best.text < #line and find_link(best.text, 1) then
      -- **[a title](url)**: a link inside a bold, italic or strike span
      vim.list_extend(out, md_chunks(best.text, best.hl, { link = S.link }))
    else
      out[#out + 1] = { best.text, best.hl, link = best.url }
    end
    pos = best.e + 1
  end
  if #out == 0 then
    out = { { line, base } }
  end
  return out
end

-- wrap(), for a line already styled by md_chunks: the widths are those of the
-- text shown, so a link wraps by its TITLE and never shows its Markdown (wrap()
-- on the raw line split "[a title](url)" at its spaces, and the pieces were no
-- links any more). Spaces become one, none at a row's ends; a word wider than
-- `width` goes out alone. A word's pieces keep their chunk's hl and link; the
-- space between two words keeps the chunk that it was in. Returns rows of chunks.
local function wrap_chunks(chunks, width)
  local words, cur, gap = {}, nil, nil
  for _, ch in ipairs(chunks) do
    local text, pos = ch[1] or "", 1
    while pos <= #text do
      local s, e = text:find("%s+", pos)
      local stop = s and s - 1 or #text
      if stop >= pos then
        if not cur then
          cur = { parts = {}, w = 0, gap = gap }
          words[#words + 1] = cur
        end
        local piece = text:sub(pos, stop)
        cur.parts[#cur.parts + 1] = { piece, ch }
        cur.w = cur.w + vim.fn.strdisplaywidth(piece)
      end
      if not s then
        break
      end
      cur, gap, pos = nil, ch, e + 1
    end
  end
  local rows, row, roww, last = {}, nil, 0, nil
  local function put(text, src)
    if last == src then
      row[#row][1] = row[#row][1] .. text
    else
      row[#row + 1] = { text, src[2], link = src.link }
      last = src
    end
  end
  for _, wd in ipairs(words) do
    if row and roww + 1 + wd.w <= width then
      put(" ", wd.gap)
      roww = roww + 1
    else
      rows[#rows + 1] = row
      row, roww, last = {}, 0, nil
    end
    for _, p in ipairs(wd.parts) do
      put(p[1], p[2])
    end
    roww = roww + wd.w
  end
  rows[#rows + 1] = row or {}
  return rows
end

-- POST-PASS over one md_chunks() call's output: re-styles valid @mention slices
-- (S.mention) inside chunks whose hl is exactly `base` — i.e. plain unstyled text
-- only; a chunk already carrying S.code/bold/italic/strike/link is left alone byte
-- for byte, so a mention inside `code spans` or **bold** stays styled as that, never
-- re-tagged as a mention. Splits a matching chunk into up to 3 pieces (before /
-- mention / after) but never changes the concatenated text — every input byte is
-- re-emitted in exactly one output chunk, which is what keeps clip_chunks/wrap's
-- width math (computed on the ORIGINAL md_chunks output elsewhere) still valid
-- here: this only ever SPLITS a chunk, never trims or pads it.
-- `prev_char` is the last byte of whatever text preceded THIS chunk list in the
-- source line (nil when this is genuinely the line's own start) — needed because
-- is_boundary for a mention at column 0 of chunk N must see the last character of
-- chunk N-1, not fall back to "line start" just because it's chunk-relative column 0.
local function style_mentions(chunks, base, S)
  if not S.mention then
    return chunks
  end
  local out, prev_char = {}, nil
  for _, ch in ipairs(chunks) do
    local text, hl = ch[1], ch[2]
    if hl ~= base or not text:find("@", 1, true) then
      out[#out + 1] = ch
    else
      local pos = 1
      for _, m in ipairs(mention._scan(text, prev_char)) do
        local s, e = m[1] + 1, m[2] -- 1-based inclusive slice of `text`
        if s > pos then
          out[#out + 1] = { text:sub(pos, s - 1), hl }
        end
        out[#out + 1] = { text:sub(s, e), S.mention }
        pos = e + 1
      end
      if pos <= #text then
        out[#out + 1] = { text:sub(pos), hl }
      end
    end
    if #text > 0 then
      prev_char = text:sub(-1)
    end
  end
  return out
end

-- Bakes a content row's bar + chunks + right-pad into the old flat virt_lines chunk
-- list (the format render.lua's band pipeline consumes). Internal to the M.to_virt_lines
-- serializer only — thread.build itself returns STRUCTURED rows (see below); nothing
-- else bakes a bar/pad chunk into a row's content anymore.
local function row(bar_hl, content, bg_hl, width)
  local barstr = barchar() .. " "
  local r = { { barstr, bar_hl } }
  local used = vim.fn.strdisplaywidth(barstr)
  for _, c in ipairs(content) do
    -- a FRESH { text, hl } pair, not the structured chunk itself: a chunk table
    -- carries a named `role` key alongside its [1]/[2] array slots, and nvim's
    -- lua->api conversion for virt_lines rejects a table that mixes integer and
    -- string keys ("Cannot convert given Lua table" — it can no longer tell the
    -- table is a list). role is a build()/panel._rows_to_chat concern only; the
    -- virt_lines API never sees it.
    r[#r + 1] = { c[1], c[2] }
    used = used + vim.fn.strdisplaywidth(c[1])
  end
  if used < width then
    r[#r + 1] = { string.rep(" ", width - used), bg_hl }
  end
  return r
end

-- STRUCTURED row constructors — thread.build's actual output shape. No bar chunk,
-- no right-padding chunk: those are baked in by the serializers (M.to_virt_lines for
-- the read-only band; panel._rows_to_chat for the real-text chat buffer). `chunks`
-- entries keep chunk[1]=text, chunk[2]=hl positional (so downstream indexing stays
-- natural) plus a named `role` field ("header"|"meta"|"body"|"code"|"tag") that
-- drives external-renderer (markview/treesitter) body-dropping in _rows_to_chat.
local function content_row(rows, agent, bar_hl, bg_hl, chunks)
  rows[#rows + 1] = { kind = "content", agent = agent, bar_hl = bar_hl, bg_hl = bg_hl, chunks = chunks }
end

local function rule_row(rows, agent, char, bar_hl, rule_hl)
  rows[#rows + 1] = { kind = "rule", agent = agent, char = char, bar_hl = bar_hl, rule_hl = rule_hl }
end

-- Tag every chunk in `chunks` with `role` (mutates in place) and returns it, so
-- call sites can inline it: content_row(rows, agent, bar, bg, mark_role(chunks, "body")).
local function mark_role(chunks, role)
  for _, ch in ipairs(chunks) do
    ch.role = role
  end
  return chunks
end

-- Treesitter-highlight a fenced code block for the inline band (virt_lines can't run
-- a real highlighter, so we tokenize the block ourselves). Returns a per-line list of
-- {text, hl} chunks where hl = { code_hl, "@capture" } — the code_hl keeps the code-box
-- bg under the token's theme colour. Returns nil (→ caller falls back to monotone) for
-- any language without a parser/query, or on any error. Everything is pcall-guarded.
local function ts_chunks_uncached(code_lines, lang, code_hl)
  local has_ts = vim.treesitter and vim.treesitter.get_string_parser and vim.treesitter.query
  if not has_ts then
    return nil
  end
  local norm = (vim.treesitter.language.get_lang and vim.treesitter.language.get_lang(lang)) or lang
  local src = table.concat(code_lines, "\n")
  local okp, parser = pcall(vim.treesitter.get_string_parser, src, norm)
  if not okp or not parser then
    return nil
  end
  local okq, query = pcall(vim.treesitter.query.get, norm, "highlights")
  if not okq or not query then
    return nil
  end
  local cols = {} -- [0-based row] -> { [0-based byte col] = "@capture" } (last wins)
  local ok = pcall(function()
    local trees = parser:parse()
    local root = trees and trees[1] and trees[1]:root()
    if not root then
      return
    end
    for id, node in query:iter_captures(root, src, 0, -1) do
      local name = query.captures[id]
      if name and name:sub(1, 1) ~= "_" then
        local sr, sc, er, ec = node:range()
        for r = sr, math.min(er, #code_lines - 1) do
          local line = code_lines[r + 1] or ""
          local from = (r == sr) and sc or 0
          local to = (r == er) and ec or #line
          cols[r] = cols[r] or {}
          for c = from, to - 1 do
            cols[r][c] = "@" .. name
          end
        end
      end
    end
  end)
  if not ok then
    return nil
  end
  local out = {}
  for i, line in ipairs(code_lines) do
    local r, chunks, c, n = i - 1, {}, 0, #line
    while c < n do
      local hl = cols[r] and cols[r][c]
      local j = c + 1
      while j < n and (cols[r] and cols[r][j]) == hl do
        j = j + 1
      end
      chunks[#chunks + 1] = { line:sub(c + 1, j), hl and { code_hl, hl } or code_hl }
      c = j
    end
    out[i] = #chunks > 0 and chunks or { { "", code_hl } }
  end
  return out
end

-- Bounded content-keyed memoization: a streaming code block grows by one key per
-- delta (its text changes every frame), so this is a cache with a hard cap, not an
-- unbounded map. code_hl is PART of the key — the you/agent bubble tint is baked
-- into the cached chunks' hl, so the same code text quoted in both a you-turn and
-- an agent-turn must not share an entry (it would paint the other bubble's tint).
-- NEVER cache a nil result — a missing parser/transient failure must retry every
-- call, not wedge into a permanent miss. clip_chunks (below) never MUTATES a chunk
-- table it's handed — on the "fits" branch it copies the chunk REFERENCE into a new
-- output array, only allocating a fresh table for the truncated boundary chunk — so
-- a cached chunk table can be safely shared across many rows/builds. M._ts_stats is
-- a test seam (thread_spec asserts hits > 0 on a second build of the same code text).
local ts_cache = {}
local ts_cache_n = 0
M._ts_stats = { hits = 0, misses = 0 }

local function ts_chunks(code_lines, lang, code_hl)
  if not lang or lang == "" or #code_lines == 0 then
    return nil
  end
  local key = lang .. "\0" .. tostring(code_hl) .. "\0" .. table.concat(code_lines, "\n")
  local cached = ts_cache[key]
  if cached ~= nil then
    M._ts_stats.hits = M._ts_stats.hits + 1
    return cached
  end
  M._ts_stats.misses = M._ts_stats.misses + 1
  local out = ts_chunks_uncached(code_lines, lang, code_hl)
  if out ~= nil then
    if ts_cache_n >= 64 then
      ts_cache = {} -- reset BEFORE storing, don't evict piecemeal: keeps memory flat
      ts_cache_n = 0 -- under streaming, and the entry that crossed the cap survives
    end
    ts_cache[key] = out
    ts_cache_n = ts_cache_n + 1
  end
  return out
end

-- Truncate a chunk list to a display width (the inline band doesn't wrap code).
-- Never mutates its input chunk tables (see ts_chunks' cache-sharing note above).
-- The boundary cut is by DISPLAY cells, not characters: strcharpart counts chars,
-- and `room` chars of CJK/emoji can be ~2×`room` cells — an over-wide clip here
-- used to blow past maxw and (via the table renderer's second whole-row clip)
-- could even eat the row's closing wall.
local function clip_chunks(chunks, maxw)
  local out, used = {}, 0
  for _, ch in ipairs(chunks) do
    local w = vim.fn.strdisplaywidth(ch[1])
    if used + w <= maxw then
      out[#out + 1] = ch
      used = used + w
    else
      local room = maxw - used - 1
      local cut = ""
      if room > 0 then
        cut = vim.fn.strcharpart(ch[1], 0, room) -- chars ≥ cells: start high, shave down
        while cut ~= "" and vim.fn.strdisplaywidth(cut) > room do
          cut = vim.fn.strcharpart(cut, 0, vim.fn.strchars(cut) - 1)
        end
      end
      out[#out + 1] = { cut .. "…", ch[2] }
      break
    end
  end
  return out
end

-- Builds ONE turn's header chunk list (the row right after the divider): the
-- author name/status on turn 1, the range label + optional #tag on turn 1, and the
-- trailing "· draft" marker on an unsent turn. Pure extraction from the old build()
-- loop — identical strings/hls/ordering, just named and given a `role` per chunk.
local function turn_header(comment, t, i, is_last, status, agent, standalone)
  local header
  if agent then
    header = { { "agent ↩", "ObelusReplyHeader", role = "header" } }
  else
    header = { { t.author or "you", "ObelusThreadHeader", role = "header" } }
    if i == 1 and not standalone then -- a chat view's record has no range, status or chips
      if status == "resolved" then
        header[#header + 1] = { "  ✓", "ObelusReplyHeader", role = "header" }
      elseif status == "needs_response" then
        header[#header + 1] = { "  ⚑ needs response", "ObelusReplyHeader", role = "header" }
      end
      header[#header + 1] = { "  " .. format.range_label(comment), "ObelusThreadMeta", role = "meta" }
      if comment.ask then
        -- the ask chip: same typography as a tag chip, so the header reads
        -- "you  L12-L12  ?ask" — a question, not review feedback
        -- role "chip", not "tag": the panel drops "tag" segs under markview
        -- (which paints #tags itself) — nothing paints "?ask" but us
        header[#header + 1] = { "  ", "ObelusThreadMeta", role = "meta" }
        header[#header + 1] = { "?ask", "ObelusThreadTag", role = "chip" }
      end
      if comment.tag and comment.tag ~= "" then
        -- the separator spaces ride the meta hl, NOT the chip: the pill bg starts
        -- exactly at the '#' (painting the gap looked like lopsided left padding)
        header[#header + 1] = { "  ", "ObelusThreadMeta", role = "meta" }
        header[#header + 1] = { "#" .. comment.tag, "ObelusThreadTag", role = "tag" }
      end
    end
    -- the trailing "you" turn is the UNSENT draft (a new comment, or a reply you're writing):
    -- mark it "· draft" until it's dispatched, so it reads as editable rather than sent
    if is_last and not comment.dispatching and not t.committed then -- obelus.api: a sent turn is no draft
      header[#header + 1] = { "  · draft", "ObelusThreadMeta", role = "meta" }
    end
  end
  return header
end

-- table detection -----------------------------------------------------------
-- Shared shape between pad_table_edges (external-mode blank-line padding, below)
-- and the builtin table-box detector in body_rows' md path: a row of `| cell |
-- cell |`, and a GFM alignment separator of only `-`, `:`, `|`, and spaces.
local function is_table_row(l)
  return l:match("^%s*|.*|%s*$") ~= nil
end
local function is_table_sep(l)
  return l:match("^%s*|[%s:%-|]+|%s*$") ~= nil
end

-- Preferred content width for a comment's whole conversation — the SOURCE-derived
-- sizing panel.fit_rooted/preview_base_width grow-or-shrink the popup to (see those
-- for the recipe). Measured at the SOURCE (the turns' raw stored text), never the
-- rendered chat buffer: rendered lines are already wrapped to the CURRENT window
-- width, so measuring THEM oscillates (shrink -> rebuild narrower -> lines rewrap ->
-- shrink again). Source text is width-independent: STABLE across refits.
--
-- Same fence/table walk as pad_table_edges/body_rows above (duplicated, not shared —
-- those two build OUTPUT rows; this only measures, so it skips their line-splicing).
-- Returns two widths:
--   hard_w — max display width over lines INSIDE a fenced code block or a table row
--            (is_table_row/is_table_sep): content that cannot rewrap without visual
--            damage (broken columns, mis-highlighted code), so it may push the popup
--            past the comfort base, up to the editor cap.
--   soft_w — max display width over every other (prose) line: prose wraps fine, so
--            the caller caps it at the comfort base instead of letting it grow the
--            popup (an unbroken long word/URL still wraps — just not at a word
--            boundary — so it's deliberately NOT hard content).
function M.pref_width(comment)
  local store = require("obelus.store")
  local hard_w, soft_w = 0, 0
  if not comment then
    return hard_w, soft_w
  end
  for _, t in ipairs(store.turns(comment)) do
    local lines = vim.split(t.text or "", "\n", { plain = true })
    local fence = nil -- backtick count of the OPEN fence (nil = not in a code block)
    local li, ln = 1, #lines
    while li <= ln do
      local raw = lines[li]
      local bt = raw:match("^%s*(`+)")
      if bt and #bt >= 3 and not fence then
        fence = #bt -- OPEN fence
        hard_w = math.max(hard_w, vim.fn.strdisplaywidth(raw))
        li = li + 1
      elseif fence and bt and #bt >= fence and raw:match("^%s*`+%s*$") then
        fence = nil -- CLOSE fence (bare backticks, at least as long as the open)
        hard_w = math.max(hard_w, vim.fn.strdisplaywidth(raw))
        li = li + 1
      elseif fence then
        hard_w = math.max(hard_w, vim.fn.strdisplaywidth(raw)) -- inside the block
        li = li + 1
      elseif is_table_row(raw) and li < ln and is_table_sep(lines[li + 1]) then
        hard_w = math.max(hard_w, vim.fn.strdisplaywidth(raw), vim.fn.strdisplaywidth(lines[li + 1]))
        li = li + 2
        while li <= ln and is_table_row(lines[li]) do
          hard_w = math.max(hard_w, vim.fn.strdisplaywidth(lines[li]))
          li = li + 1
        end
      else
        soft_w = math.max(soft_w, vim.fn.strdisplaywidth(raw))
        li = li + 1
      end
    end
  end
  return hard_w, soft_w
end

-- With the scoped markview render (tables.use_virt_lines=false), markview draws a
-- table's top/bottom border on the REAL blank lines around it — a table hugging
-- text silently loses those borders. obelus owns the markdown it hands to the
-- external renderer, so normalize the RENDERED copy here (never the stored text):
-- insert a blank line before/after any table block that doesn't already have one.
-- Fence-aware (mirrors body_rows' own `+` open/close rules) so a `|`-table inside a
-- fenced code sample is left untouched. REVERT: delete this function and its one
-- call site to restore raw pass-through.
local function pad_table_edges(lines)
  local out = {}
  local fence = nil -- backtick count of the OPEN fence (nil = not in a code block)
  local i, n = 1, #lines
  while i <= n do
    local raw = lines[i]
    local bt = raw:match("^%s*(`+)")
    if bt and #bt >= 3 and not fence then
      fence = #bt -- OPEN fence
      out[#out + 1] = raw
      i = i + 1
    elseif fence and bt and #bt >= fence and raw:match("^%s*`+%s*$") then
      fence = nil -- CLOSE fence (bare backticks, at least as long as the open)
      out[#out + 1] = raw
      i = i + 1
    elseif fence then
      out[#out + 1] = raw -- inside the block: never a table
      i = i + 1
    elseif is_table_row(raw) and i < n and is_table_sep(lines[i + 1]) then
      -- pad BEFORE when the preceding line is non-blank — INCLUDING when the table
      -- is the turn's very first line (#out == 0): the buffer row above it is then
      -- the turn's "agent ↩" header row, and markview would draw the table's top
      -- border overlay ONTO the header, shoving it to the right of the box
      if #out == 0 or out[#out] ~= "" then
        out[#out + 1] = ""
      end
      out[#out + 1] = raw
      out[#out + 1] = lines[i + 1]
      i = i + 2
      while i <= n and is_table_row(lines[i]) do
        out[#out + 1] = lines[i]
        i = i + 1
      end
      -- pad AFTER symmetrically — a table as the turn's LAST line would otherwise
      -- get its bottom border drawn on the next turn's header (or divider) row
      if i > n or lines[i] ~= "" then
        out[#out + 1] = ""
      end
    else
      out[#out + 1] = raw
      i = i + 1
    end
  end
  return out
end

-- builtin table box + list helpers ------------------------------------------

-- Wraps a list/task/ordered line's remainder to (inner - leadw) once a marker has
-- claimed `leadw` display cells, so a wrapped continuation lines up under the
-- first line's TEXT instead of rejoining at column 0. `marker` prefixes the FIRST
-- piece only; every later piece gets `leadw` plain spaces instead.
-- A marker so wide it would squeeze the hang-wrap below the same 12-cell floor
-- `inner` itself uses (a deeply nested bullet in a sliver-narrow band) falls back
-- to the plain collapse-and-wrap — bounded output beats preserved indentation
-- there; the marker glyph itself still survives (wrap keeps non-space tokens).
local function wrap_hanging(marker, remainder, inner, leadw)
  if leadw <= 0 or leadw > math.max(inner - 12, 0) then
    return wrap(marker .. remainder, inner)
  end
  local pieces = wrap(remainder, inner - leadw)
  if #pieces == 0 then
    pieces = { "" }
  end
  local out = { marker .. pieces[1] }
  for i = 2, #pieces do
    out[#out + 1] = string.rep(" ", leadw) .. pieces[i]
  end
  return out
end

-- A line of only -/*/_ (3+, optional surrounding space): a Markdown horizontal
-- rule. Checked only outside fences/tables (see body_rows' dispatch order).
local function is_hr(l)
  return l:match("^%s*%-%-%-+%s*$") ~= nil or l:match("^%s*%*%*%*+%s*$") ~= nil or l:match("^%s*___+%s*$") ~= nil
end

-- Splits one GFM table row into trimmed cells. NOT a naive split on `|`: a pipe
-- inside a backtick code span (`` `a|b` ``) is cell CONTENT per GFM, and `\|` is
-- the GFM escape for a literal pipe — a raw split would cut the code span in half
-- and silently drop trailing cells (real content loss in a review tool). An
-- unbalanced backtick degrades to "the rest of the row is one cell", which still
-- loses no text. Drops the leading/trailing EMPTY field the outer pipes produce
-- (a malformed row missing an outer pipe on one side degrades gracefully).
local function table_cells(l)
  local parts, cur = {}, {}
  local in_code = false
  local i, n = 1, #l
  while i <= n do
    local ch = l:sub(i, i)
    if ch == "\\" and l:sub(i + 1, i + 1) == "|" then
      cur[#cur + 1] = "|" -- GFM escaped pipe: literal cell content
      i = i + 2
    elseif ch == "`" then
      in_code = not in_code
      cur[#cur + 1] = ch
      i = i + 1
    elseif ch == "|" and not in_code then
      parts[#parts + 1] = table.concat(cur)
      cur = {}
      i = i + 1
    else
      cur[#cur + 1] = ch
      i = i + 1
    end
  end
  parts[#parts + 1] = table.concat(cur)
  if parts[1] and parts[1]:match("^%s*$") then
    table.remove(parts, 1)
  end
  if parts[#parts] and parts[#parts]:match("^%s*$") then
    table.remove(parts, #parts)
  end
  for i2, p in ipairs(parts) do
    parts[i2] = p:match("^%s*(.-)%s*$")
  end
  return parts
end

-- Parses a detected table block (header row, GFM separator row, then body rows —
-- see the two-line lookahead in body_rows) into header/body cells + per-column
-- alignment from the separator's colons (:--- left, ---: right, :--: center; no
-- colons defaults left).
local function parse_table(block)
  local header = table_cells(block[1])
  local aligns = {}
  for i, seg in ipairs(table_cells(block[2])) do
    local l, r = seg:match("^(:?)%-*(:?)$")
    if l == ":" and r == ":" then
      aligns[i] = "center"
    elseif r == ":" then
      aligns[i] = "right"
    else
      aligns[i] = "left"
    end
  end
  local body = {}
  for i = 3, #block do
    body[#body + 1] = table_cells(block[i])
  end
  return header, aligns, body
end

-- Widest-first column shrink, shared by table_block_rows (styled/rendered cell
-- widths, builtin renderer) and fit_one_table below (raw markdown cell widths,
-- markview-mode source fitting). Repeatedly takes one cell off the CURRENT widest
-- column until `chrome + sum(widths)` fits `target`, or every column has hit the
-- 3-cell floor — whichever comes first (a still-too-wide result is a real, expected
-- outcome: table_block_rows falls back to its whole-row clip_chunks safety net;
-- fit_table_cells just ships the best-effort fit — see its own note). Mutates
-- `widths` in place; returns the final total for callers that want it.
local function shrink_col_widths(widths, ncol, chrome, target)
  local FLOOR = 3
  local total = chrome
  for _, w in ipairs(widths) do
    total = total + w
  end
  while total > target do
    local wi, wv = 1, widths[1]
    for i = 2, ncol do
      if widths[i] > wv then
        wi, wv = i, widths[i]
      end
    end
    if wv <= FLOOR then
      break -- every column is at (or under) the floor — stop; caller's own fallback applies
    end
    widths[wi] = wv - 1
    total = total - 1
  end
  return total
end

-- Shrinks + rebuilds ONE over-wide table BLOCK's raw markdown lines to fit `budget`
-- display cells per row, preserving each column's separator alignment colons.
-- Column widths are the RAW cell text's display width (unlike table_block_rows,
-- there's no styled/markers-stripped measurement available here — this runs on
-- markdown text markview hasn't parsed yet). Truncation is plain TEXT truncation
-- (vim.fn.strcharpart), not clip_chunks: a cut markdown span (an unclosed `` ` `` or
-- `**`) can leave a stray marker dangling in that one cell — acceptable, since
-- markview reparses this text fresh on every render (a stray marker degrades just
-- that cell's styling, it doesn't corrupt the table or leak into neighbours).
-- The budget must count WRAP CAPACITY, not visible width. In a wrapped window
-- nvim breaks lines at raw-text-plus-inline-virt width: CONCEALED characters take
-- zero visible cells but still consume wrap capacity, and inline virt_text adds
-- capacity on top. A rendered markview row therefore consumes, beyond the
-- per-column stripped maxima the fit targets: (1) ncol+1 inline `│` border
-- glyphs (the raw `|`s they conceal ALSO still count), (2) that row's OWN
-- concealed marker cells — backticks, **bold**, ~~strike~~, link URLs, and the
-- `\` of every re-escaped pipe build_row emits — measured directly as the
-- emitted-raw minus stripped width, worst row wins, and (3) markview's 2 inline
-- pad cells per code span, plus alignment pads lifting every other row up to the
-- column's measure maximum (markview measures a cell as stripped+2 per span) —
-- together bounded by 2 cells per span on per-column span maxima. Under-budget
-- and the row physically wraps, breaking the whole box; over-budget is only a
-- cosmetically narrower table — a +2 slack covers the stragglers (fit_cell's
-- re-closed backtick, stripper inexactness on exotic markup).

-- Approximate markview's marker-STRIPPED cell measurement (it conceals inline
-- markers before aligning columns): drop backticks, **/__ bold, */_ italic, ~~
-- strike, and collapse [label](url) to label. Exact for plain cells (headers,
-- most data); a cell with exotic markup can be a cell or two off, which shows as
-- a 1-2 cell markview pad on just that cell — same class of tie it was before,
-- but no longer on EVERY short cell.
local function stripped_w(text)
  local t = text:gsub("%[([^%]]*)%]%([^)]*%)", "%1")
  t = t:gsub("`", ""):gsub("%*%*", ""):gsub("__", ""):gsub("~~", ""):gsub("%*", "")
  return vim.fn.strdisplaywidth(t)
end

-- complete `code` spans in one cell (pairs of backticks); truncation can only
-- ever LOWER this (fit_cell re-closes at most the spans that were already there),
-- so a pre-fit count stays a valid upper bound for the fitted table
local function span_count(text)
  local _, ticks = text:gsub("`", "")
  return math.floor(ticks / 2)
end

-- one cell's concealed-but-capacity-consuming cells, AS EMITTED: raw minus
-- stripped width covers every concealed span kind (backticks, **bold**,
-- ~~strike~~, link URLs), and each bare pipe costs one more cell — parse_table
-- unescaped it, but build_row re-emits it as `\|` whose backslash is concealed
local function cell_conceal(cell)
  local _, pipes = cell:gsub("|", "")
  return vim.fn.strdisplaywidth(cell) - stripped_w(cell) + pipes
end

-- Measure a table block the way markview will RENDER it: per-column stripped
-- maxima (markview's alignment metric) plus the wrap-capacity margin derived
-- above. The conceal term is the WORST ROW's total (each row only pays for its
-- own concealed markers), not a sum of column maxima — that distinction is what
-- keeps narrow-sidebar tables from being over-shrunk; the span-pad term does use
-- column maxima, because alignment pads lift every row up to them.
--
-- The SAME margin serves render-markdown mode, where it strictly OVER-covers
-- (measured empirically, headless probe on a fitted table in a wrapped float):
-- render-markdown draws its `│` borders and delimiter row as OVERLAY virt_text
-- (zero wrap capacity, unlike markview's inline glyphs — the whole ncol+1 term is
-- unused) and its inline alignment pads lift every row exactly to the WIDEST
-- row's raw width, so a fitted row's rendered capacity is chrome + Σ(stripped
-- maxima) + worst-row conceal — the margin's span-pad + border + slack terms
-- (≥ ncol+3 cells) are pure headroom there. A per-renderer margin would only buy
-- back those few cells of table width; not worth two tuned constants.
local function measure_table(block)
  local header, _, body = parse_table(block)
  local ncol = #header
  local rows = { header }
  for _, r in ipairs(body) do
    rows[#rows + 1] = r
  end
  local widths, pads = {}, 0
  for i = 1, ncol do
    local w, s = 0, 0
    for _, r in ipairs(rows) do
      w = math.max(w, stripped_w(r[i] or ""))
      s = math.max(s, span_count(r[i] or ""))
    end
    widths[i] = w
    pads = pads + 2 * s
  end
  local conceal = 0
  for _, r in ipairs(rows) do
    local rc = 0
    for i = 1, ncol do
      rc = rc + cell_conceal(r[i] or "")
    end
    conceal = math.max(conceal, rc)
  end
  local margin = (ncol + 1) + pads + conceal + 2 -- borders + pads/aligns + worst-row conceal + slack
  return ncol, widths, margin, header, body
end

local function fit_one_table(block, budget)
  local ncol, widths, margin, header, body = measure_table(block)
  local chrome = 3 * ncol + 1 -- "| " + " | " + " |" — same chrome shape as table_block_rows
  shrink_col_widths(widths, ncol, chrome, budget - margin)

  -- Truncate AND pad, both by the STRIPPED measure: markview pads any cell whose
  -- stripped width is under the column max with an inline virt pad AT THE PIPE
  -- POSITION — the same position as its border `│` mark, and nvim's tie-break
  -- between two same-col inline marks can draw the border BEFORE the pad,
  -- shifting that row's border a few cells left of the aligned column (the
  -- "stray tick" header glitch). Pre-padding every cell to the column's stripped
  -- width means markview computes a ZERO pad — no pad mark, no tie, no drift.
  -- (Padding by RAW width — the first attempt — skewed marker-carrying cells the
  -- other way; stripped is the measure markview actually uses.)
  local function fit_cell(text, w)
    local tw = stripped_w(text)
    if tw <= w then
      return text .. string.rep(" ", w - tw)
    end
    -- truncate by STRIPPED display width, not chars: strcharpart counts
    -- characters, and a CJK/emoji cell cut to w-1 CHARS can still be ~2(w-1)
    -- CELLS wide — the row would physically wrap, which is the exact markview
    -- breakage this exists to prevent. Stripped (not raw) is the budget's own
    -- metric: comparing raw width here over-truncated marker-carrying cells by
    -- the width of their markers.
    local cut = vim.fn.strcharpart(text, 0, math.max(w - 1, 0))
    while cut ~= "" and stripped_w(cut) > math.max(w - 1, 0) do
      cut = vim.fn.strcharpart(cut, 0, vim.fn.strchars(cut) - 1)
    end
    -- a cut that landed INSIDE a `code` span leaves an odd backtick — the unclosed
    -- span shows its raw backtick and skews markview's per-cell measurement. Close
    -- it (one extra raw cell, covered by the measure_table margin's slack).
    local _, ticks = cut:gsub("`", "")
    if ticks % 2 == 1 then
      cut = cut .. "`"
    end
    cut = cut .. "…"
    local cw = stripped_w(cut)
    if cw < w then
      cut = cut .. string.rep(" ", w - cw)
    end
    return cut
  end

  -- table_cells UNESCAPED any `\|` to a literal pipe when parsing; re-emitting that
  -- bare pipe would split the rebuilt row into extra columns on markview's reparse.
  -- Re-escape pipes OUTSIDE code spans (a `|` inside backticks is literal per GFM
  -- and escaping it there would render the backslash).
  local function escape_bare_pipes(text)
    local out, in_code = {}, false
    for i = 1, #text do -- byte-wise is fine: ` and | are ASCII
      local ch = text:sub(i, i)
      if ch == "`" then
        in_code = not in_code
      end
      if ch == "|" and not in_code then
        out[#out + 1] = "\\|"
      else
        out[#out + 1] = ch
      end
    end
    return table.concat(out)
  end

  local function build_row(cells)
    local parts = {}
    for i = 1, ncol do
      parts[#parts + 1] = escape_bare_pipes(fit_cell(cells[i] or "", widths[i]))
    end
    return "| " .. table.concat(parts, " | ") .. " |"
  end

  -- rebuild the separator preserving each column's OWN alignment colons (":---",
  -- "---:", ":--:") at the new width — read straight off the raw separator segments
  -- rather than parse_table's aligns (which collapses ":---" and plain "---" to the
  -- same "left", losing exactly the distinction this has to preserve).
  local function build_sep()
    local segs = table_cells(block[2])
    local parts = {}
    for i = 1, ncol do
      local seg = segs[i] or ""
      local l = seg:match("^:") ~= nil
      local r = seg:match(":$") ~= nil
      local dashes = math.max(widths[i] - (l and 1 or 0) - (r and 1 or 0), 1)
      parts[#parts + 1] = (l and ":" or "") .. string.rep("-", dashes) .. (r and ":" or "")
    end
    return "| " .. table.concat(parts, " | ") .. " |"
  end

  local out = { build_row(header), build_sep() }
  for _, r in ipairs(body) do
    out[#out + 1] = build_row(r)
  end
  return out
end

-- markview-mode ONLY: pad the INTERIOR lines of fenced code blocks with trailing
-- spaces up to `target` display cells — markview's MarkviewCode highlight spans
-- the raw line, so padding the RAW text gives every code row one uniform,
-- full-chat-width recessed box. markview's own `min_width` knob would be the
-- obvious lever, but the installed version ignores it in render_block (verified
-- empirically: min_width=60 in the effective config, pads unchanged) — padding
-- the rendered COPY (same precedent as pad_table_edges/fit_table_cells; the
-- stored text is never touched) is deterministic on any markview version.
-- Fence marker lines are left alone (labels/conceal own them); already-long
-- lines are left alone (never truncate here). REVERT: delete this fn + call.
local function pad_code_blocks(lines, target)
  if target <= 0 then
    return lines
  end
  local out = {}
  local fence = nil
  for _, raw in ipairs(lines) do
    local bt = raw:match("^%s*(`+)")
    if bt and #bt >= 3 and not fence then
      fence = #bt
      out[#out + 1] = raw
    elseif fence and bt and #bt >= fence and raw:match("^%s*`+%s*$") then
      fence = nil
      out[#out + 1] = raw
    elseif fence then
      local w = vim.fn.strdisplaywidth(raw)
      out[#out + 1] = w < target and (raw .. string.rep(" ", target - w)) or raw
    else
      out[#out + 1] = raw
    end
  end
  return out
end

-- markview-mode ONLY (md == false, called from body_rows right after
-- pad_table_edges): fixes a table row that would otherwise physically WRAP when
-- displayed. markview's wrap-bracketed render (panel.lua's mv_render_scoped) only
-- lies about `wrap` for the DURATION of its own synchronous render call — the real
-- window still has wrap=true afterward, and an over-wide row wraps at that point,
-- which breaks markview's table box (its own source: wrap breaks table rendering).
-- obelus already owns the RENDERED markdown copy handed to markview (same precedent
-- as pad_table_edges above), so pre-shrink any table block whose rows exceed
-- `budget` on OUR copy before markview ever sees it: same widest-first shrink as
-- table_block_rows (the builtin renderer), applied to raw text instead of styled
-- chunks. Fence-aware, same open/close rules as pad_table_edges — duplicated here
-- rather than factored out, so pad_table_edges' already-pinned behaviour can't be
-- disturbed by a shared-helper change; see that function's fence walk for the
-- identical shape. REVERT: delete this function (+ fit_one_table/shrink_col_widths
-- above, if unused elsewhere) and its one call site in body_rows.
--
-- Idempotence is load-bearing, not just tidy: this runs on EVERY fill of EVERY
-- markview turn (not once), so a narrow table (every row already <= budget) MUST
-- come back byte-identical — any rewrite of an already-fitting table would show up
-- as visible per-frame churn even though nothing changed.
local function fit_table_cells(lines, budget)
  local out = {}
  local fence = nil -- backtick count of the OPEN fence (nil = not in a code block)
  local i, n = 1, #lines
  while i <= n do
    local raw = lines[i]
    local bt = raw:match("^%s*(`+)")
    if bt and #bt >= 3 and not fence then
      fence = #bt
      out[#out + 1] = raw
      i = i + 1
    elseif fence and bt and #bt >= fence and raw:match("^%s*`+%s*$") then
      fence = nil
      out[#out + 1] = raw
      i = i + 1
    elseif fence then
      out[#out + 1] = raw
      i = i + 1
    elseif is_table_row(raw) and i < n and is_table_sep(lines[i + 1]) then
      local block = { raw, lines[i + 1] }
      i = i + 2
      while i <= n and is_table_row(lines[i]) do
        block[#block + 1] = lines[i]
        i = i + 1
      end
      -- fits-check on the same metric fit_one_table fits to — the RENDERED wrap
      -- capacity (per-column stripped maxima + chrome + margin), not raw line
      -- width: column maxima can come from DIFFERENT rows, so no single raw line
      -- reflects the width markview aligns every row up to
      local ncol, widths, margin = measure_table(block)
      local needed = 3 * ncol + 1 + margin
      for _, w in ipairs(widths) do
        needed = needed + w
      end
      local fits = needed <= budget
      if fits then
        -- safety net for what the parsed measure can't see (a row with MORE cells
        -- than the header, exotic markup the stripper mismeasures): any raw line
        -- wider than the margin allows still triggers the refit
        for _, l in ipairs(block) do
          if vim.fn.strdisplaywidth(l) > budget - margin then
            fits = false
            break
          end
        end
      end
      if fits then
        for _, l in ipairs(block) do
          out[#out + 1] = l
        end
      else
        for _, l in ipairs(fit_one_table(block, budget)) do
          out[#out + 1] = l
        end
      end
    else
      out[#out + 1] = raw
      i = i + 1
    end
  end
  return out
end

-- One table cell: inline spans styled via md_chunks (code/bold/... work inside a
-- cell), padded to the column width with PLAIN spaces around the styled chunks,
-- per the separator row's alignment for this column. `width` can be SMALLER than
-- the cell's natural width — table_block_rows' widest-first shrink fits the whole
-- table to the available width by narrowing columns below what some cells need —
-- so an over-wide cell is ellipsized (clip_chunks, same as a truncated code line)
-- rather than left to blow out the column.
local function pad_cell(text, width, align, base_hl, S)
  local styled = md_chunks(text, base_hl, S)
  local w = 0
  for _, c in ipairs(styled) do
    w = w + vim.fn.strdisplaywidth(c[1])
  end
  if w > width then
    styled = clip_chunks(styled, width)
    w = 0
    for _, c in ipairs(styled) do
      w = w + vim.fn.strdisplaywidth(c[1])
    end
  end
  local room = math.max(width - w, 0)
  local padl, padr = 0, room
  if align == "right" then
    padl, padr = room, 0
  elseif align == "center" then
    padl = math.floor(room / 2)
    padr = room - padl
  end
  local out = {}
  if padl > 0 then
    out[#out + 1] = { string.rep(" ", padl), base_hl }
  end
  for _, c in ipairs(styled) do
    out[#out + 1] = c
  end
  if padr > 0 then
    out[#out + 1] = { string.rep(" ", padr), base_hl }
  end
  return out
end

-- Builtin (md=true) table renderer: turns a detected block into an aligned box.
-- Border/junction rows are OUR OWN chunks in meta_hl, so the bubble tint is
-- guaranteed underneath them whether the theme is opaque or transparent. Header
-- cells render in the turn's Bold hl, body cells in body_hl. Never wraps a row —
-- an overflowing row is clipped exactly like a code line (clip_chunks:
-- strcharpart + "…").
local function table_block_rows(rows_out, block, agent, bar, bg, meta_hl, body_hl, bold_hl, S, inner)
  local header, aligns, body = parse_table(block)
  local ncol = #header
  -- width measures the RENDERED (markers-stripped) cell text — the same measurement
  -- pad_cell pads against below — so a `**bold**` cell doesn't inflate its column by
  -- the four marker characters that never actually show up on screen.
  local function cell_w(text, base_hl)
    local w = 0
    for _, c in ipairs(md_chunks(text, base_hl, S)) do
      w = w + vim.fn.strdisplaywidth(c[1])
    end
    return w
  end
  local widths = {}
  for i = 1, ncol do
    local w = cell_w(header[i] or "", bold_hl)
    for _, r in ipairs(body) do
      w = math.max(w, cell_w(r[i] or "", body_hl))
    end
    widths[i] = w
  end

  -- Shrink columns to fit `inner` BEFORE laying out any row, so every emitted row
  -- (border/header/separator/body) shares the same fitted widths and the box's
  -- walls line up. Chrome = the "│ " lead + " │ " between columns + " │" trail
  -- data_row builds below: 2 + 3*(ncol-1) + 2 == 3*ncol + 1.
  local chrome = 3 * ncol + 1
  shrink_col_widths(widths, ncol, chrome, inner)
  -- Still too wide (every column already at the 3-cell floor): the final whole-row
  -- clip_chunks in emit() below is the last-resort safety net, same as before this
  -- change — a table box can still lose its right wall in that extreme case.

  local function border(l, mid, r)
    local parts = {}
    for i = 1, ncol do
      parts[#parts + 1] = string.rep("─", widths[i] + 2)
    end
    return { { l .. table.concat(parts, mid) .. r, meta_hl } }
  end

  local function data_row(cells, base_hl)
    local out = { { "│ ", meta_hl } }
    for i = 1, ncol do
      for _, ch in ipairs(pad_cell(cells[i] or "", widths[i], aligns[i], base_hl, S)) do
        out[#out + 1] = ch
      end
      out[#out + 1] = { i < ncol and " │ " or " │", meta_hl }
    end
    return out
  end

  local function emit(chunks)
    content_row(rows_out, agent, bar, bg, mark_role(clip_chunks(chunks, inner), "body"))
  end

  emit(border("╭", "┬", "╮"))
  emit(data_row(header, bold_hl))
  emit(border("├", "┼", "┤"))
  for _, r in ipairs(body) do
    emit(data_row(r, body_hl))
  end
  emit(border("╰", "┴", "╯"))
end

-- The display-only rows an obelus.api backend reported for a turn (see
-- api._meta_of): tool and notice lines, the latest thinking while no reply text
-- has arrived, the error message. One line each, in the reply's meta colour,
-- clipped to the width. Never turns: a send carries only the user's text.
-- `wrapped` (opts.wrap_meta, only obelus.chatview passes it): a row wider than
-- `inner` wraps onto more rows, like body text, instead of being cut (a single
-- word wider than `inner` is left whole for the window's own wrap)
local function meta_lines(rows, list, inner, wrapped)
  for _, text in ipairs(list) do
    for _, piece in ipairs(wrapped and wrap(text, inner) or { text }) do
      local chunks = { { piece, "ObelusReplyMeta" } }
      chunks = wrapped and chunks or clip_chunks(chunks, inner)
      content_row(rows, true, "ObelusReplyBar", "ObelusReplyBg", mark_role(chunks, "meta"))
    end
  end
end

local function meta_rows_of(meta, above)
  local out = {}
  for _, r in ipairs(meta.rows) do
    if above == nil or r.above == above then
      out[#out + 1] = r.text
    end
  end
  return out
end

-- the thinking band: the latest rows of the wrapped thinking, "… " before the
-- first when earlier text is not shown
local function thinking_lines(meta, inner)
  local lines = wrap(meta.thinking, math.max(inner - 2, 8))
  local max = require("obelus.api")._META.thinking_rows
  local first = math.max(#lines - max + 1, 1)
  local out = {}
  for i = first, #lines do
    out[#out + 1] = ((i == first and (first > 1 or meta.cut)) and "… " or "") .. lines[i]
  end
  return out
end

-- Appends ONE turn's body rows: either the in-box "thinking…" spinner (streaming
-- agent reply with no delta yet) or the fence/markdown/code walker that splits the
-- turn text into body/code content rows. Pure extraction from the old build() loop
-- — identical parsing/wrapping/highlighting, just appending structured rows instead
-- of baked chunk-lists. `live`/`spinner` come from opts (thread.build no longer
-- requires jobs/progress — see M.build).
local function body_rows(rows, t, agent, bar, bg, code, body_hl, meta_hl, md, inner, live, spinner, links)
  if agent and (t.text == nil or t.text == "") and live then
    -- streaming agent reply not yet started: spinner in the box
    content_row(rows, agent, bar, bg, { { spinner .. " thinking…", meta_hl, role = "meta" } })
    return
  end
  local bold = agent and "ObelusReplyBold" or "ObelusThreadBold"
  -- level 1/2 headers get the turn's accent-coloured Header hl; level 3+ stays Bold
  local header_hl = agent and "ObelusReplyHeader" or "ObelusThreadHeader"
  local italic = agent and "ObelusReplyItalic" or "ObelusThreadItalic"
  local strike = agent and "ObelusReplyStrike" or "ObelusThreadStrike"
  local link = agent and "ObelusReplyLink" or "ObelusThreadLink"
  local code_label_hl = agent and "ObelusReplyCodeLabel" or "ObelusThreadCodeLabel"
  local mention_hl = agent and "ObelusReplyMention" or "ObelusThreadMention"
  local S = { code = code, bold = bold, italic = italic, strike = strike, link = link, mention = mention_hl }
  local fence = nil -- backtick count of the OPEN fence (nil = not in a code block)
  local code_lang, code_buf = "", {} -- buffered block + its language, for treesitter
  local function flush_code()
    local hl = ts_chunks(code_buf, code_lang, code) -- per-line chunks, or nil
    for ci, cl in ipairs(code_buf) do
      local chunks = hl and hl[ci]
      if chunks then
        chunks = clip_chunks(chunks, inner)
      else
        local l = cl -- monotone fallback: verbatim, code-styled, truncated
        if vim.fn.strdisplaywidth(l) > inner then
          l = vim.fn.strcharpart(l, 0, inner - 1) .. "…"
        end
        chunks = { { l, code } }
      end
      -- language label: right-aligned on the block's FIRST row only, room permitting
      if ci == 1 and code_lang ~= "" then
        local used = 0
        for _, ch in ipairs(chunks) do
          used = used + vim.fn.strdisplaywidth(ch[1])
        end
        if used + #code_lang + 2 <= inner then
          chunks[#chunks + 1] = { string.rep(" ", inner - used - vim.fn.strdisplaywidth(code_lang) - 1), code }
          chunks[#chunks + 1] = { code_lang, code_label_hl }
        end
      end
      content_row(rows, agent, bar, code, mark_role(chunks, "code")) -- code bg fills the whole row
    end
    code_buf = {}
  end
  local lines = vim.split(sanitize(t.text) or "", "\n", { plain = true })
  -- Narration greying: while THIS turn is the one actively streaming (live), the
  -- WHOLE turn is provisional — every prose line greys (meta_hl), including the
  -- latest block. (It used to render the last block white as the "probable
  -- answer", but that made each line flash white then retire to grey as the next
  -- block arrived — visually noisier than one uniform "working…" grey.) The real
  -- answer turns white exactly once, when the stream settles: stream_finish
  -- stores the collapsed final block and live goes false. Scoped to the
  -- plain-prose path below (headers/quotes/lists/paragraphs), which is what
  -- narration text actually looks like; code/table/hr rows are left unstyled by
  -- this. (The old narration_end boundary — stream.lua's final_start, still
  -- stored by store.stream_update — is deliberately unused here now; the
  -- collapse at finish still uses the collector's own offset.)
  -- NB (md path only): the md==false branch rewrites `lines`
  -- (pad_table_edges/fit_table_cells/pad_code_blocks) AFTER this point, which
  -- would shift line indices — and treesitter mode renders live turns md==false.
  local narration_line
  if agent and live and md then
    narration_line = {}
    for li = 1, #lines do
      narration_line[li] = true
    end
  end
  local function greyed(chunks, grey)
    if not grey then
      return chunks
    end
    local out = {}
    for i, ch in ipairs(chunks) do
      out[i] = { ch[1], meta_hl, link = ch.link }
    end
    return out
  end
  if not md then
    -- external renderer (markview/treesitter): pad table blank-lines on OUR copy
    -- only — see pad_table_edges above. REVERT: delete this call to restore
    -- raw pass-through.
    lines = pad_table_edges(lines)
    -- then fit any over-wide table's COLUMNS to the render width — see
    -- fit_table_cells above. The per-block ncol-aware markview margin
    -- (measure_table's margin) is subtracted inside; pass the plain available width.
    lines = fit_table_cells(lines, inner)
    -- and give fenced code lines a uniform full-width recessed box — see
    -- pad_code_blocks above. -6 leaves room for markview's own lead/trail pads
    -- so a padded line can never physically wrap.
    lines = pad_code_blocks(lines, inner - 6)
  end
  local li, ln = 1, #lines
  while li <= ln do
    local raw = lines[li]
    local bt = md and raw:match("^%s*(`+)")
    if bt and #bt >= 3 and not fence then
      -- OPEN fence: remember its length so only a >= -length bare fence closes it
      -- (a 4-backtick block can contain literal ``` fences without closing early)
      fence = #bt
      code_lang = raw:match("^%s*`+%s*([%w_%-%+%.]+)") or ""
      li = li + 1
    elseif fence and bt and #bt >= fence and raw:match("^%s*`+%s*$") then
      flush_code() -- CLOSE fence (bare backticks, at least as long as the open)
      fence = nil
      li = li + 1
    elseif fence then
      code_buf[#code_buf + 1] = raw -- inside the block (incl. shorter literal fences)
      li = li + 1
    elseif md and is_table_row(raw) and li < ln and is_table_sep(lines[li + 1]) then
      -- Same two-line (header + separator) lookahead as pad_table_edges: a header
      -- row that has streamed in WITHOUT its separator yet (li == ln, nothing to
      -- look ahead at) simply fails this check and falls through to the plain-line
      -- branch below — it renders as a raw line for this frame, and the very next
      -- delta re-runs this check and "upgrades" it to a box once the separator
      -- lands. No separate streaming state needed.
      local block = { raw, lines[li + 1] }
      li = li + 2
      while li <= ln and is_table_row(lines[li]) do
        block[#block + 1] = lines[li]
        li = li + 1
      end
      table_block_rows(rows, block, agent, bar, bg, meta_hl, body_hl, bold, S, inner)
    elseif md and is_hr(raw) then
      content_row(rows, agent, bar, bg, mark_role({ { string.rep("─", inner), meta_hl } }, "body"))
      li = li + 1
    else
      -- per source line: lift # headers (level-aware hl), > quotes, task/ordered/
      -- bullet markers to their glyphs. leadw/marker_text/lead_chunk (list lines
      -- only) drive the hanging-indent wrap below.
      local lhl, line, leadw, lead_chunk, marker_text, remainder = body_hl, raw, 0, nil, nil, nil
      local hashes = md and raw:match("^(#+)%s+")
      if hashes then
        line, lhl = raw:gsub("^#+%s+", ""), (#hashes <= 2 and header_hl or bold)
      elseif md and raw:match("^%s*>%s?") then
        line, lhl = (raw:gsub("^%s*>%s?", "│ ")), meta_hl
      elseif md then
        local tindent, tmark = raw:match("^(%s*)[-*]%s+%[([ xX])%]%s+")
        local oindent, omark = raw:match("^(%s*)(%d+[%.%)])%s+")
        local bindent = raw:match("^(%s*)[-*]%s+")
        if tindent then
          -- task list: "- [ ] x" / "- [x] x" -> glyph + text, both body_hl (no
          -- strikethrough on a checked item — keep it readable)
          marker_text = tindent .. ((tmark == " ") and "☐" or "☑") .. " "
          remainder = raw:gsub("^%s*[-*]%s+%[[ xX]%]%s+", "")
          leadw = vim.fn.strdisplaywidth(marker_text)
        elseif oindent then
          -- ordered list: the marker ("1.") is its OWN meta_hl chunk; the rest
          -- goes through md_chunks like everything else
          lead_chunk = { oindent .. omark .. " ", meta_hl }
          leadw = vim.fn.strdisplaywidth(oindent .. omark .. " ")
          marker_text, remainder = "", raw:gsub("^%s*%d+[%.%)]%s+", "")
        elseif bindent then
          -- bullet: stays inline text (mirrors the pre-existing "-/* " -> "• ")
          marker_text = bindent .. "• "
          remainder = raw:gsub("^(%s*)[-*]%s+", "")
          leadw = vim.fn.strdisplaywidth(marker_text)
        end
      end
      -- when markview owns rendering (md=false) keep the raw line whole so it
      -- can wrap/parse it itself; in-house mode hard-wraps to the band width,
      -- with a hanging indent for list continuations (marker_text ~= nil)
      local pieces, styled
      if md and links and find_link(raw, 1) then
        -- a chat view (opts.link_titles): style first, then wrap what shows
        local lead, rest, w = "", line, inner
        if marker_text ~= nil then
          lead, rest = marker_text, remainder
          if leadw > 0 and leadw <= math.max(inner - 12, 0) then
            w = inner - leadw -- as wrap_hanging
          else
            lead, rest = "", marker_text .. remainder
          end
        end
        styled = wrap_chunks(md_chunks(rest, lhl, S), w)
        for si, chunks in ipairs(styled) do
          local pad = si == 1 and lead or (w < inner and string.rep(" ", leadw) or "")
          if pad ~= "" then
            table.insert(chunks, 1, { pad, lhl })
          end
        end
        pieces = styled
      elseif md and marker_text ~= nil then
        pieces = wrap_hanging(marker_text, remainder, inner, leadw)
      else
        pieces = md and wrap(line, inner) or { line }
      end
      for pi, l in ipairs(pieces) do
        local chunks
        if styled then
          chunks = l
          l = table.concat(vim.tbl_map(function(ch)
            return ch[1]
          end, chunks))
        else
          chunks = md and md_chunks(l, lhl, S) or { { l, lhl } }
        end
        -- builtin renderer only (md == true); markview owns styling in the other
        -- mode and can't be told about @ separately. Guard on "@" present before
        -- ever calling into style_mentions/M._scan — most lines have none.
        if md and l:find("@", 1, true) then
          chunks = style_mentions(chunks, lhl, S)
        end
        if lead_chunk and pi == 1 then
          local merged = { lead_chunk }
          for _, ch in ipairs(chunks) do
            merged[#merged + 1] = ch
          end
          chunks = merged
        end
        content_row(rows, agent, bar, bg, mark_role(greyed(chunks, narration_line and narration_line[li]), "body"))
      end
      li = li + 1
    end
  end
  if fence then
    flush_code() -- a fenced block left open at the end of the turn
  end
end

---Build a comment's conversation as STRUCTURED rows (rule rows + content rows with
---per-chunk roles). Two thin serializers turn these into the old baked formats:
---M.to_virt_lines (the read-only inline/rooted band) and panel._rows_to_chat (the
---real-text chat buffer). Pure formatter — no transport/progress/jobs requires:
---opts.live (a job actually backs this dispatch) and opts.spinner (the current
---glyph) come from the caller (jobs.live(c) / progress.frame()).
---@param comment table
---@param width integer full text width of the window
---opts.standalone (only obelus.chatview passes it): the first turn's header has
---no range label (a chat view's record is anchored to no lines); opts.wrap_meta
---(likewise): thinking, tool, notice and error rows wrap instead of being cut.
---opts.link_titles (only obelus.chatview passes it): a line with a link wraps by
---what shows, so a long link never breaks into its Markdown.
---@param opts? table { markdown?: boolean, rules?: boolean, with_code?: boolean, hide_draft?: boolean, live?: boolean, spinner?: string, standalone?: boolean, wrap_meta?: boolean, link_titles?: boolean }
function M.build(comment, width, opts)
  opts = opts or {}
  local store = require("obelus.store")
  local md = opts.markdown ~= false
  local rules = opts.rules ~= false
  local inner = math.max(12, width - 3)
  local status = comment.status or "open"
  local turns = store.turns(comment)
  local rows = {}
  local live = opts.live == true
  local spinner = opts.spinner or "⠋"
  -- an obelus.api backend's display-only rows (nil for every other thread)
  local api = comment.backend and package.loaded["obelus.api"]
  local meta = api and api._meta_of(comment) or nil
  -- the ONE agent turn the rows belong to (api._meta_of matched it by the user
  -- turn's turn_id); never another turn — a failed turn's rows get their own block
  local meta_turn
  if meta and meta.turn then
    for _, t in ipairs(turns) do
      if t == meta.turn then
        meta_turn = t
      end
    end
  end

  -- one block per conversation turn (you / agent), oldest first
  for i, t in ipairs(turns) do
    -- when the reply box is open (hide_draft), the trailing draft lives IN the box, so don't
    -- render it in the history too; a read-only view (band / hover preview) still shows "· draft"
    if opts.hide_draft and i == #turns and t.author == "you" and not comment.dispatching and not t.committed then
      goto continue
    end
    local agent = t.author == "agent"
    local bar = agent and "ObelusReplyBar" or "ObelusThreadBar"
    local ruleN = agent and "ObelusReplyRuleN" or "ObelusThreadRuleN"
    local bg = agent and "ObelusReplyBg" or "ObelusThreadBg"
    local code = agent and "ObelusReplyCode" or "ObelusThreadCode"
    local body_hl = agent and "ObelusReplyText" or "ObelusThreadText"
    local meta_hl = agent and "ObelusReplyMeta" or "ObelusThreadMeta"

    -- divider before each turn: bar tick in the bright turn colour but NO bg (barN)
    -- so the bar stays one continuous line without a tinted square crossing the
    -- rule; the dashes are neutral so the bubble tint stops at the rule
    local barN = agent and "ObelusReplyBarN" or "ObelusThreadBarN"
    if rules then
      rule_row(rows, agent, i == 1 and "─" or "┄", barN, ruleN)
    end

    content_row(rows, agent, bar, bg, turn_header(comment, t, i, i == #turns, status, agent, opts.standalone))

    -- the commented code snippet on the original comment (so a multi-line /
    -- partial selection is visible without the file, e.g. in the sidebar)
    if i == 1 and opts.with_code and comment.selected_text and #comment.selected_text > 0 then
      for _, l in ipairs(comment.selected_text) do
        local s = "▏ " .. l
        if vim.fn.strdisplaywidth(s) > inner then
          s = vim.fn.strcharpart(s, 0, inner - 1) .. "…" -- code: truncate, don't wrap
        end
        content_row(rows, agent, bar, bg, { { s, meta_hl, role = "meta" } })
      end
    end

    -- Narration greying + the in-box spinner are PER-TURN states: only the
    -- turn actually being streamed into is provisional. `live` alone is
    -- THREAD-level (a job backs this dispatch) — passing it to every turn
    -- greyed the WHOLE history while a reply streamed (earlier FINALIZED
    -- answers flashed grey until the stream settled). The in-flight turn is
    -- the store's stream handle when one exists (survives a draft-save
    -- pushing a you-turn past it), else — no handle (one-shot/legacy) — the
    -- trailing agent turn.
    local turn_live = live and (comment._stream_turn == t or (comment._stream_turn == nil and agent and i == #turns))
    if meta and t == meta_turn then
      meta_lines(rows, meta_rows_of(meta, true), inner, opts.wrap_meta)
      if turn_live and meta.thinking then -- api._meta_of drops it once the reply has text
        meta_lines(rows, thinking_lines(meta, inner), inner, opts.wrap_meta)
      end
    end
    body_rows(rows, t, agent, bar, bg, code, body_hl, meta_hl, md, inner, turn_live, spinner, opts.link_titles)
    if meta and t == meta_turn then
      meta_lines(rows, meta_rows_of(meta, false), inner, opts.wrap_meta)
    end
    ::continue::
  end

  -- standalone "thinking" spinner only when no agent turn has started yet (one-shot
  -- dispatch); streaming replies render their own in-box spinner on the empty agent
  -- turn, so we must NOT also show this once deltas make that turn non-empty
  local tail = turns[#turns]
  local spinning = live and not (tail and tail.author == "agent")
  if spinning then
    if rules then
      rule_row(rows, true, "┄", "ObelusReplyRuleN", "ObelusReplyRuleN")
    end
    content_row(
      rows,
      true,
      "ObelusReplyBar",
      "ObelusReplyBg",
      { { "agent ↩", "ObelusReplyHeader", role = "header" } }
    )
    content_row(
      rows,
      true,
      "ObelusReplyBar",
      "ObelusReplyBg",
      { { spinner .. " thinking…", "ObelusReplyMeta", role = "meta" } }
    )
  end

  -- a failed turn's rows (its streamed reply was dropped; your message, the last
  -- turn, waits to be sent again): their own agent block under it, like the
  -- standalone spinner's, ending in the error message when there is one
  local orphan = meta and meta.failed and not spinning
  if orphan then
    local list = meta_rows_of(meta)
    if meta.error then
      list[#list + 1] = "error: " .. meta.error
    end
    if #list == 0 then
      orphan = false
    else
      if rules then
        rule_row(rows, true, "┄", "ObelusReplyRuleN", "ObelusReplyRuleN")
      end
      content_row(
        rows,
        true,
        "ObelusReplyBar",
        "ObelusReplyBg",
        { { "agent ↩", "ObelusReplyHeader", role = "header" } }
      )
      meta_lines(rows, list, inner, opts.wrap_meta)
    end
  end

  if rules then
    local la = spinning or orphan or (tail and tail.author == "agent")
    rule_row(
      rows,
      la,
      "─",
      la and "ObelusReplyRuleN" or "ObelusThreadRuleN",
      la and "ObelusReplyRuleN" or "ObelusThreadRuleN"
    )
  end

  return rows
end

---Serialize thread.build's structured rows into the read-only band's baked
---virt_lines format (a flat { {text, hl}, ... } chunk list per row): the bar chunk
---first, then content, then a trailing pad chunk so the bubble bg fills the row.
---Byte-for-byte identical to the pre-refactor M.build output — render.lua's
---cap_rows/reply_anchor pagination math and the markview_spec-era behaviour both
---depend on this exact shape.
---@param rows table structured rows from M.build
---@param width integer full text width of the window (must match M.build's width)
function M.to_virt_lines(rows, width)
  local out = {}
  for _, r in ipairs(rows) do
    if r.kind == "rule" then
      -- "<bar> " (matching content rows) then dashes, so the rule aligns with the
      -- text column instead of starting one cell to its left
      out[#out + 1] = {
        { barchar() .. " ", r.bar_hl },
        { string.rep(r.char, math.max(width - 2, 1)), r.rule_hl },
      }
    else
      out[#out + 1] = row(r.bar_hl, r.chunks, r.bg_hl, width)
    end
  end
  return out
end

return M
