# Auth — Complete Project Handoff & Architecture State

**Last updated:** 2026-12-08  
**Repository:** `/Users/bryantneil/Programming/Auth/`  
**Installed App Bundle:** `/Applications/Auth.app`  
**Codebase Scale:** 77 Swift files · 23,798 lines (`Sources/Auth/` + `Sources/AuthCore/`)

> Attach this file at the start of any new chat so the assistant has 100% architectural, implementation, persistence, UI, and test-baseline context without needing to re-discover what was built.

---

## 1. Quick Resume Context & Non-Negotiable Constraints

1. **Product Concept:** **Auth** is a native macOS 14+ (SwiftUI + AppKit) desktop client combining **Antigravity** (`agy acp`) and **Claude** (`claude-agent-acp`) directly over ACP (JSON-RPC 2.0 NDJSON over stdio) inside an infinite 2D outward-branching **Canvas + Chat + Full-Page** workspace.
2. **Project Isolation:** This repository (`/Users/bryantneil/Programming/Auth/`) is completely separate from `/Users/bryantneil/Programming/versace/`. Never read or modify `versace`.
3. **Zero External Dependencies / CLT-Only Build:**
   - Defined in `Package.swift` (`swift-tools-version: 5.9`, platform `.macOS(.v14)`), targets `AuthCore` and `Auth`.
   - Zero SwiftPM packages, zero `WKWebView`, zero `xcodebuild` (uses Command Line Tools + `./build.sh`).
4. **Preserve Aesthetic & Proportions:** Treat all existing colors, dark/warm-light themes (`Theme.swift`), typography (`STIXTwoMath`, monospace/pill styles), card spacing, and toolbar minimalism as intentional constraints. Do not redesign the UI unprompted.
5. **Strict Backward-Compatible Persistence:** Any new fields added to `BlockNode`, `CanvasDocument`, `CanvasConnector`, `CanvasDataItem`, `CanvasSummary`, or `Preferences` **must** be optional or have defaults decoded via `decodeIfPresent` so existing JSON canvases on disk load cleanly.

Prior design/plan documents already in this folder for deep historical reference:
- `PLAN.md` — Initial V1 architecture & ACP protocol spec
- `DESIGN.md` — Rich Markdown, syntax highlighting, PTY terminal, command palette, theme/icons spec
- `V2_UPGRADE_PLAN.md` — 2D resize, full-canvas context, split panes, Data panel spec
- `V3_UPGRADE_PLAN.md` — 120Hz ProMotion pipeline, unlimited sizing, marquee/inline composer, visual arrows, CoreText 2D math, undo/redo, Side Chat dock sync

---

## 2. Everything Implemented to Date

### Core V1 (ACP Engine, Branching Canvas & Full-Page Morph)
- **Direct Local ACP Integration (`ACPTransport`, `ACPClient`, `AgentManager`, `BinaryResolver`):**
  - Spawns `agy acp` and `claude-agent-acp` directly over stdio NDJSON without extra API keys or wrapper proxies.
  - Supports session lifecycle (`initialize`, `session/new`, `session/resume`, `session/load`, `session/prompt`, `session/cancel`, `authenticate`), OAuth sign-in helpers (`WorkspaceController+Agents.swift`), sticky per-provider Model & Thought/Effort pickers, and tool permission policies (`ask` vs `autoInWorkspace` confined to the attached workspace path in `WorkspaceController+Permissions.swift`).
- **2D Outward Branching Canvas + Zoom Morph (`InfiniteCanvasView`, `BlockCardView`, `BlockPageView`, `MainShellView`):**
  - Root prompts flow vertically; follow-ups branch horizontally outward (`TreeLayoutEngine`), each card displaying the full AI answer (`fixedSize(vertical: true)`) or scrolling cleanly when given a custom height.
  - Double-clicking a card (or pinching in past `2.40×`) smoothly morphs into full-screen Page Mode (`PageMorph`); pinching out charges the exit ring back to Canvas Mode.
  - Tool executions render expandable `ToolCallCardView`s with inline unified diffs and touched-file metadata.

### Design System & Rich IDE Controls (`DESIGN.md`)
- **Theming & Brand Vectors (`Theme.swift`, `BrandIcons.swift`, `AppIcon.swift`):** Antigravity-inspired Dark mode, Claude-inspired warm Light mode, and System sync; custom vector `AntigravityIcon`, `ClaudeIcon`, and generated `AppIcon.icns`.
- **Rich Markdown Engine (`MarkdownParser`, `RichInlineRenderer`, `SyntaxHighlighter`, `MarkdownContentView`):**
  - GFM headings, nested ordered/unordered/task lists, tables with alignment, callouts (`[!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]`, `[!CAUTION]`), inline code pills, syntax-highlighted fenced code blocks (Swift, Python, JS/TS, JSON, Bash, Diff, etc. + lossless streaming prefix tokenization), and clickable `file://` chips resolved against the workspace (`WorkspaceFileIndex`).
- **Native PTY Terminal (`LocalPTYSession`, `RightTerminalPane`):** Real `forkpty(/bin/zsh)` terminal with VT/ANSI screen buffer, scrollback, alternate screen, DECSTBM scroll regions, Unicode/combining glyphs, incremental `NSTextStorage` rendering, and `⌃`` / `⌃'` toggle.
- **Command Palette & Block Search (`CommandPaletteView`):** Fuzzy-ranked `⌘⇧P` palette and `⌘F` block search.

### V2 Upgrade (`V2_UPGRADE_PLAN.md`)
- **Multi-Window & Split Canvas (`AppDelegate`, `WindowSession`, `RightSplitCanvasPane`):** Open any canvas in a new window (`⌘⇧N`) or side-by-side Split Canvas in the right pane; all sessions observe the shared `WorkspaceController` live while keeping per-window camera, selection, and pane state.
- **8-Edge 2D Card Resize (`CardResizeHandles`, `TreeLayoutEngine.resized2D`):** Free width + height resizing from any edge or corner (anchoring opposite sides), double-click handle reset, and 8 visual `CardColor` swatches (`CardColorPopover` + branch tinting).
- **Full-Canvas Shared AI Context & Isolation (`CanvasContextBuilder`, `BranchContextBuilder`):**
  - Scopes prompts strictly to **one** `CanvasDocument` (`fullCanvas` default or `branchOnly` toggle), injecting `<canvas_data>`, `<other_canvas_cards>`, `<active_branch_lineage>`, and `<focused_cards>` within a 28,000-character budget.
  - Linear same-agent continuations (`SessionRouter.reuseParent`) send incremental `<canvas_update>` deltas instead of repeating known history.
- **Right Auxiliary Hub & Kaggle-Style Data Panel (`RightAuxiliaryPane`, `RightDataPane`, `DataMetadataSniffer`, `WorkspaceController+Data`):** Unified right panel (`Hub` · `Chat` · `Terminal` · `Data` · `Split Canvas`) with drag-and-drop or linked/managed dataset attachments (never loads multi-GB files into RAM; sniffs CSV/JSON/Parquet schemas asynchronously) and top-bar `HitClippedHostingView` preventing panned cards from intercepting chrome clicks.
- **Pin, Archive, Fork & Export (`SidebarView`, `CanvasExporter`, `CanvasMoreMenuPopover`):** Pin/archive canvases, export Markdown, fork any subtree to a standalone canvas.

### V3 Upgrade (`V3_UPGRADE_PLAN.md`)
- **Unlimited Card Sizing & Wider Zoom:** Removed upper card width/height caps (`minCardWidth = 160`, `minCardHeight = 96`, `finiteSanityLimit = 100_000`) and expanded zoom to `0.10...3.00`.
- **ProMotion 120Hz Pipeline (`CanvasDisplaySync`, `CanvasGestureHost`, `CanvasCamera`, `MarkdownRenderCache`):**
  - `DisplayLinkCoalescer` (`CADisplayLink` up to 120Hz, auto-pauses when idle), GPU-tiled `DotGridLayer`, WindowServer `CALayer.shadowPath` `CardShadowView`, `Equatable` cards under a single world-transform container, and bounded `NSCache` caches (`MarkdownRenderCache`, ~12 MB ceiling).
- **Lazy ACP Startup, Idle Sleep & Resource HUD (`AgentManager`, `ResourceMonitor`):**
  - 0 MB child agent RAM on app launch; pickers populate instantly from `catalog_cache.json`.
  - Background timer auto-sleeps idle ACP workers (`idleAgentSleepMinutes = 15`), plus manual **Sleep Idle Agents Now** and `⌘⇧I` **Performance HUD** (FPS + Mach footprint + child RSS).
  - Non-blocking `WorkspaceFileIndex.index(for:)` and removed `.mouseMoved` monitor for 0.0% idle CPU.
- **Multi-Step Undo/Redo & Non-Destructive Delete (`CanvasUndoManager`, `CanvasUndoStack`):**
  - 50-step per-canvas Undo/Redo (`⌃Z` / `⌘Z` and `⌃⇧Z` / `⌃Y` / `⌘⇧Z`) covering card deletes, moves/group-moves, resizes, size resets, colors, merges, tidy layout, inline spawns, and visual connectors.
  - Keyboard `Delete`/`Backspace` deletes selected cards non-destructively (re-parenting surviving children to the deleted card's nearest surviving ancestor and cleaning up touched connectors).
- **One-Finger Marquee Selection, `⌘+Click`, Group Actions & Inline Canvas Composer:**
  - `CanvasBackgroundInteractView` handles 1-finger marquee drag selection, Space+drag pan, and double/triple-click anywhere on empty canvas to spawn `InlineCanvasComposer` right at that spot.
  - `⌘+Click`/`⇧+Click` multi-selects cards and surfaces `MultiSelectFloatingToolbar` (AI Merge, Quick Combine, Ask AI About Selection `<focused_cards>`, 8 batch swatches, Align/Arrange Row/Stack Column/Match Width, Copy Markdown, Fork Selection to New Canvas, Delete).
- **Purely Visual Aesthetic Arrows (`ConnectorLayer`, `CanvasConnector`):**
  - Drag from any of 4 card hover ports (with magnetic snap) or click Connect (`arrow.up.right`) to draw Bézier arrows between any two cards.
  - Supports smart `.auto` nearest-face anchors, dashed/solid toggle, 8 colors, source/target flip, optional midpoint labels, 24-segment polyline hit-testing, and `Delete` removal—100% ignored by `CanvasContextBuilder` and `TreeLayoutEngine`.
- **Native 2D TeX Math Engine (`MathAST`, `MathParser`, `MathTypesetter`, `MathBlockView`):**
  - Pure CoreText/CoreGraphics 2D box-model typesetter using macOS's preinstalled `STIXTwoMath-Regular` + `STIXTwoText` fonts (zero `WKWebView`).
  - Supports display blocks (`$$...$$`, `\[...\]`, `\begin{aligned|cases|pmatrix|bmatrix|vmatrix|Bmatrix|Vmatrix|matrix|gathered}`) with Copy LaTeX button, plus baseline-aligned 2D inline equations routed via `MathSyntaxDetector.needs2DRender`. Bounded parser depth/iteration guards prevent crashes on partial streaming LaTeX.
- **Direct Bottom ↔ Side Chat Switcher & Draft Sync (`PromptComposerView`, `RightChatPane`, `WindowSession`):**
  - `WindowSession.composerDraftText` syncs live across Bottom Bar, Empty Canvas composer, and Right Sidebar Chat, each exposing a direct **Side Chat** / **Bottom** toggle pill right inside the composer.

### Architecture Audit & Implementation Waves 1–3 (Latest Improvements)

#### Wave 1 — Quick Wins (A1–A6)
- **A1 (Crash & Leak Fixes):** Added `.environmentObject(session)` to `CardColorPopover` in `BlockPageView` (preventing Page Mode color-picker crash); removed unused `WindowSession` retention from `AppDelegate.showSettings`.
- **A2 (Off-Main-Thread Save):** `WorkspaceController.saveNow(_:)` now captures value-type `CanvasDocument` and runs `CanvasStore.makeEncoder().encode(docCopy)` + `atomicWrite` on `ioQueue`.
- **A3 (Double-Render & Multi-Select Pin):** Replaced `@State`-mutating `derivedChildCounts()` inside `InfiniteCanvasView.body` with pure `computeChildCounts(for:)`; pinned all `session.selectedBlockIds` inside `visibleBlocks` so offscreen selected cards never cull mid-drag.
- **A4 (Provenance, Bounded Merge & Dedup):** Added optional `focusedBlockIds: [UUID]?`, `mergeSourceIds: [UUID]?`, `mergeACPPrompt: String?` on `BlockNode` (`decodeIfPresent`); added bounded `WorkspaceController.buildMergePrompt` respecting `maxTotalContextChars`; persisted provenance across `submitPrompt`/`mergeBlocks`/`runBlock` so Retrying focused/merged cards works; excluded `focusedBlockIds` from `<new_canvas_cards>` in Case B warm deltas.
- **A5 (Fork Connectors & Retry Undo):** Added `WorkspaceController.remapConnectors` so `forkSubtreeToNewCanvas` and `forkSelectionToNewCanvas` preserve internal visual arrows; recorded an Undo snapshot before `retryBlock`.
- **A6 (Side Chat Sync):** Added `"Asking about N selected cards"` header pill + dismiss button and `"Selected"` filter tab inside `RightChatPane`.

#### Wave 2 — Seamless Cross-Agent Handoffs (B1 + C1 + C2)
- **B1 (Diff- & Tool-Aware Context + Fingerprinted Warm Sessions):**
  - `CanvasContextBuilder.renderToolSummary(for:budget:)` emits compact `<tool_summary>` blocks (edited file paths, `[kind:status] title`, compact line-diff excerpts, bounded command outputs) inside `renderCard` (max `600` chars background, `1,400` chars focused) and `renderLineage` (max `1,400` chars), strictly obeying `maxTotalContextChars`.
  - Upgraded `SessionContextSnapshot` (`Codable`) to track `seenBlockFingerprints: [UUID: String]` (retaining `seenBlockIds` convenience wrapper) + `CanvasDocument.sessionSnapshots: [String: SessionContextSnapshot]?` (capped at 16 entries).
  - Case B warm deltas detect modified/retried cards via `blockFingerprint(_:)` and deleted/undone cards via `<canvas_removed>`. Invalidated automatically on `retryBlock` and `applySnapshot` (Undo/Redo); `agents.onAgentExited` cleans up dangling permissions.
- **C1 (In-Place Permissions):** Rendered `PermissionBannerView` directly above `CanvasBottomComposer` (`InfiniteCanvasView`) and above `RightChatPane`'s composer (`controller.permissions(forCanvas:)`), keeping `TopBarView`'s alert pill as fallback.
- **C2 (1-Click `Switch Agent & Continue`):** Added `AgentProvider.opposite`, `WindowSession.prepareAgentHandoff(from:)` (selects parent, switches composer to opposite agent, focuses composer), and `⌥`-click `quickAgentHandoff(from:)` across `CardFloatingToolbar`, `BlockPageView` (`PageMetaHeader`), and Command Palette.

#### Wave 3 — Resilience, Concurrency & Revisions (B2 + B3 + B4 + B5)
- **B2 (Stall Watchdog & 16 MB Transport Safety):**
  - `ACPTransport` enforces `maxLineBufferBytes = 16 * 1024 * 1024` in `consumeStdout`.
  - Configurable `Preferences.streamStallTimeoutSeconds = 45` (`decodeIfPresent`); 3s watchdog timer marks stalled streaming cards via `StreamingBlockBuffer.isStalled` (automatically exempting/refreshing turns awaiting tool permissions or receiving updates) and surfaces `StallWarningBanner` with 1-click **Restart & Retry** (`restartAndRetryBlock` guarded by per-run `activeRunTokens`).
- **B3 (Parallel "Ask Both" Dual Fan-Out):**
  - Added `TreeLayoutEngine.positionsForDualPair(parent:in:heights:)`, `WorkspaceController.submitDualPrompt`, `WindowSession.submitDualPrompt` (1 undo step, concurrent Antigravity + Claude tasks, selects both cards), a compact **Both** pill beside Send in `PromptComposerView` (Bottom, Empty Canvas, Side Chat), and a Command Palette entry.
- **B4 (`StreamingStore` Isolation):**
  - Created `StreamingStore.swift` (`StreamingStore` + `StreamingBlockBuffer`) so 20Hz token/thought deltas update only `LiveStreamingCardBody`, `LiveStreamingPageBody`, and `LiveStreamingChatBody` without triggering global `WorkspaceController.documents` SwiftUI invalidations; commits cleanly on 2s checkpoints, tool calls, `finish`, `stopBlock`, `flushTextBuffers`, and `shutdown`.
- **B5 (Non-Destructive Card Revisions `< 1/2 >`):**
  - Added `BlockRevision` and optional `revisions: [BlockRevision]?` + `activeRevisionIndex: Int?` on `BlockNode` (`decodeIfPresent`).
  - `retryBlock` archives non-empty previous responses/thinking/tools into `revisions`; `selectBlockRevision` + `RevisionSwitcherPill` (`< 1/2 >` in `BlockCardView` and `BlockPageView`) let users flip between attempts non-destructively while invalidating warm session fingerprints.

### V4 UI Polish, Usage Tracker, 4-Mode Permissions & Movable Inline Chat (Latest)
- **Antigravity vs Claude Usage Tracker (`UsageTracker`, `UsageDashboardView`):**
  - Tracks per-turn requests, tokens (from ACP `usage_update` / `session/prompt` `usage` payloads, with transparent fallback estimation), and tool calls per provider/model, persisted atomically to `usage.json` (plus one-time backfill from existing canvases and read-only `~/.claude/stats-cache.json` footnote).
  - Accessible from `"View Usage"` in the Model Picker popover, the left sidebar footer, and Command Palette (`Esc` dismisses).
- **4-Mode Local Tool Permissions (`PermissionPolicy`, `PermissionPolicyPicker`):**
  - Replaced 2-mode (`ask` / `autoInWorkspace`) with Antigravity-aligned `Request Review` (`.requestReview`), `Default` (`.default`), `Auto` (`.auto`), and `Turbo` (`.turbo`), keeping backward-compatible `.ask` / `.autoInWorkspace` aliases and decoding.
  - Added `PermissionPolicyPicker` directly in `PromptComposerView`, updated `TopBarView`'s folder popover, `SettingsView`, `CommandPaletteView`, and `AgentCatalog.modeId(for:)`.
- **Movable Floating Inline Chat Box (`InlineCanvasComposer`, `InlineCanvasDraft`):**
  - Double/triple-clicking blank canvas summons a draggable floating chat box (`DragGesture` in `"canvas-world"` space with open/closed hand cursors) preserving `draftText` across moves and supporting both single submit and parallel `Ask Both` at the moved coordinates.
- **Decluttered Composer, Antigravity Model Picker & Empty Canvas (`ModelPickerPopover`, `PromptComposerView`, `InfiniteCanvasView`):**
  - Replaced tabbed model popover with unified Antigravity-style `Model` list (`GeminiSparkleIcon`, `ClaudeIcon`, inline effort labels, drill-down `‹ Model` effort selector, and `View Usage >`), removed shortcut hint text and `"New thread on canvas"` pill, added circular Send/Stop button, and redesigned `EmptyCanvasComposer` with subtle `AuthLogoMark` + personalized greeting hero and bottom-docked composer + `No Project` workspace bar.
- **Antigravity-Matched Sidebar, Luxury B&W + Crimson Theme & Typography (`SidebarView`, `Theme`, `AppIcon`, `BrandIcons`):**
  - Matched left sidebar proportions, sentence-case headers, and relative timestamps (`now`, `1h`, `6d`); integrated `Assets/auth-logo.jpg` into `AppIcon.icns` (squircle-masked) and subtle `AuthLogoMark` vectors.
  - Switched surfaces to neutral obsidian/white with restrained crimson (`0xE53935` / `0xC62020`) reserved for active focus/action signals; prioritized Antigravity-style geometric sans (`Google Sans` / `Inter` / `Avenir Next` + `JetBrains Mono`) with a Settings toggle (`Preferences.useSystemFont`).
- **V5 Reliability, Live Quotas, Git Checkpoints/Worktrees, Plan→Swarm & Composer Power-Ups (Latest):**
  - **Wave 1 (Quotas, Hardening & Attention):** `QuotaService` (`agy usage --json` 5-min cached probe, deduplicated `~/.claude/projects/**/*.jsonl` cost/cache/token analytics, observed `rate_limit_event` windows), `interaction_` clarifying-question guard (never auto-approved even under `.turbo`), `securityWarning` metadata, fail-closed `extractCheckedPaths` / `hasUnverifiablePaths`, `FailureClassifier` (`authentication`, `quotaExhausted` + reset countdown + 1-click opposite-agent handoff, `rateLimited`, `contextTooLong`, `modelUnavailable`, `providerRefused`, `agentExited`), 16 KB `ToolCallRecord.outputText` truncation cap, `ACPTransport` pipe close guard on exit, `"default"` sentinel suppression in `AgentManager`, `AttentionManager` (4-state badges: Blocked / Working / Done Unread / Idle, Dock badge, focus-aware notifications/sound, `⌘⇧A` Jump to Next Needs You), and `KeepAwakeController` (`ProcessInfo.beginActivity` while streaming).
  - **Wave 2 (Spatial Git & Plan Workflows):** `GitCheckpointEngine` (hidden `refs/auth/checkpoints/...` via isolated temp `GIT_INDEX_FILE`, `.gitignore`-safe restore with `pre-restore` backup), `RightDiffPane` (`⌘⇧G`) with inline line review comments (`ReviewCommentChip`), `GitWorktreeEngine` for isolated parallel **Ask Both** coding variants + `VariantCompareView` (`Apply Winner` + `pre-apply` backup + cleanup), and `PlanExtractor` + `executePlanSteps` (`Branch Children`, `Parallel Swarm`, `Sequential Queue`).
  - **Wave 3 (Composer Power-Ups & Project Intelligence):** `ComposerPowerUps` (`@` files/cards, `/` Quick Commands, `$` skills autocomplete, `↑`/`↓` prompt recall, `⌘S` persistent `PromptStashStore`, auto-dequeuing `QueuedPrompt`, mid-turn `Steer`, Quote/Cite excerpts, `<review_comments>/<cited_excerpts>/<referenced_files>` wrapping), `ProjectKnowledgeEngine` (opt-in `.cursorrules`/`.cursor/rules/`/`.windsurfrules`/`.clinerules`/`copilot-instructions.md` + `SKILL.md` + `"Always/Never/Prefer"` lessons injected via `<project_knowledge>`), and customizable Quick Commands in Settings & Command Palette.

---

## 3. Codebase Module Map

- **`Sources/Auth/`:** `main.swift` (routes `--self-test <phase>` to `SelfTestRunner` or launches `AuthApplication.run()`).
- **`Sources/AuthCore/App/`:**
  - `AppDelegate.swift`: NSApplication lifecycle, multi-window management, occlusion state tracking, global menu bar + `NSEvent` key monitor.
  - `Theme.swift`: Dark/Light color palette, card tint swatches, typography & geometry constants.
  - `AppIcon.swift`: Procedural runtime & `.icns` app icon generator.
- **`Sources/AuthCore/Models/`:**
  - `CanvasModels.swift`: Core data models (`CanvasDocument`, `BlockNode`, `BlockRevision`, `CanvasConnector`, `CanvasDataItem`, `CanvasSummary`, `ViewportState`, `Preferences`, `CardColor`, `AgentProvider`).
  - `ACPModels.swift`: Lossless `JSONValue`, `AgentCatalog`, `AgentConfigOption`, `PendingPermissionRequest`, ACP parsing helpers.
- **ACP & Git:**
  - `Sources/AuthCore/ACP/`: `ACPTransport.swift`, `ACPClient.swift`, `AgentManager.swift`, `BinaryResolver.swift`, `BranchContextBuilder.swift`, `CanvasContextBuilder.swift`.
  - `Sources/AuthCore/Git/`: `GitCheckpointEngine.swift` (hidden-ref checkpoints & diffs), `GitWorktreeEngine.swift` (parallel "Ask Both" worktrees & `--3way` apply).
- **`Sources/AuthCore/State/`:**
  - `WorkspaceController.swift`, `+Streaming.swift`, `+Navigation.swift`, `+Permissions.swift`, `+Data.swift`, `+Agents.swift`: Shared app state across windows, undo/redo orchestration, checkpoints/worktrees, prompt queue/steering, dual fan-out, revision switching, permissions, Data linking/uploads.
  - `WindowSession.swift`: Per-window/split state (camera, selection, movable inline draft, connector draft, chat dock mode, shared `composerDraftText`, `pendingReviewComments`, `pendingCitations`, `compareVariantGroupId`, `RightPaneTool` including `.diff`).
  - `QuotaService.swift`, `UsageTracker.swift`: Live `agy usage --json` probe, Claude JSONL cost/cache scanner, ACP turn telemetry.
  - `AttentionManager.swift`, `KeepAwakeController`, `ComposerPowerUps.swift`, `ProjectKnowledgeEngine.swift`: 4-state attention tracking, sleep prevention, `PromptStashStore`, `@`/`/`/`$` parser, repo rules/skills scanner.
  - `StreamingStore.swift`, `CanvasUndoManager.swift`, `CanvasCamera.swift`, `ResourceMonitor.swift`: 20Hz buffers, 50-step snapshot stack, camera/zoom, Mach/FPS sampler.
- **`Sources/AuthCore/Layout/`:** `TreeLayoutEngine.swift`, `PlanExtractor.swift`.
- **`Sources/AuthCore/Persistence/`:** `CanvasStore.swift`, `CanvasExporter.swift`, `DataMetadataSniffer.swift`.
- **`Sources/AuthCore/Views/`:**
  - `MainShellView.swift`, `TopBarView.swift`, `SidebarView.swift`, `SettingsView.swift`, `BrandIcons.swift`
  - `Canvas/`: `InfiniteCanvasView.swift`, `BlockCardView.swift`, `CanvasDisplaySync.swift`, `CanvasGestureHost.swift`, `CardFloatingToolbar.swift`, `CardResizeHandles.swift`, `ConnectorLayer.swift`, `InlineCanvasComposer.swift`, `MultiSelectFloatingToolbar.swift`
  - `Page/`: `BlockPageView.swift`, `PageGestureHost.swift`, `PromptComposerView.swift`, `PermissionBannerView.swift`, `ToolCallCardView.swift`
  - `RightPane/`: `RightAuxiliaryPane.swift`, `RightChatPane.swift`, `RightDataPane.swift`, `RightDiffPane.swift`, `RightSplitCanvasPane.swift`
  - `Markdown/`: `MarkdownParser.swift`, `MarkdownContentView.swift`, `MarkdownRenderCache.swift`, `RichInlineRenderer.swift`, `SyntaxHighlighter.swift`, and `Math/{MathAST.swift, MathParser.swift, MathTypesetter.swift, MathBlockView.swift}`
  - `Terminal/`: `LocalPTYSession.swift`, `RightTerminalPane.swift`
  - `Components/`: `AuthPopoverContainer.swift`, `CanvasMoreMenuPopover.swift`, `CardColorPopover.swift`, `CommandPaletteView.swift`, `ModelPickerPopover.swift`, `PermissionPolicyPicker.swift`, `UsageDashboardView.swift`, `VariantCompareView.swift`
- **`Sources/AuthCore/SelfTest/`:** `SelfTestRunner.swift`, `SelfTestPhase2.swift`, `SelfTestPhase3.swift`, `SelfTestPhase5.swift`, `SelfTestPhaseD.swift`, `SelfTestPhaseV2.swift`, `SelfTestPhaseV3.swift`, `SelfTestPhaseV5.swift`, `SelfTestLive.swift`.

---

## 4. Persistence Layout (`~/Library/Application Support/Auth/`)

- `index.json` — `[CanvasSummary]` sorted by `updatedAt` (auto-rebuilt if corrupted/missing).
- `canvases/<uuid>.json` — Full `CanvasDocument` (pretty/sorted JSON encoded asynchronously on `ioQueue` and written atomically via temp file + `replaceItemAt`).
- `preferences.json` — `Preferences` (appearance, typography `useSystemFont`, default agent/model/effort, `defaultPermissionPolicy`, binary overrides, dock/pane layout, `idleAgentSleepMinutes = 15`, `streamStallTimeoutSeconds = 45`, `showPerformanceHUD`).
- `usage.json` — `[UsageEvent]` (Antigravity vs Claude per-turn token, request, and tool telemetry).
- `prompt_stash.json` — `[StashedPrompt]` persisted per-canvas composer drafts (`⌘S`).
- `Worktrees/<variantGroupId>/` — Isolated parallel git worktrees for side-by-side "Ask Both" coding runs (cleaned on apply/discard/delete).
- `catalog_cache.json` — Cached `[AgentProvider: AgentCatalog]` for instant model/effort picker hydration on cold launch without spawning child processes.
- `Data/<canvasId>/` — Managed copies when the user explicitly uploads files (linked references remain in place on disk).
- `Scratch/<uuid>/` — Safe empty working directory when a canvas has no workspace folder attached.

---

## 5. Keyboard & Canvas Interactions Reference

| Shortcut / Gesture | Action |
|---|---|
| `⌘⇧P` | Open Command Palette |
| `⌘F` | Search Blocks on Canvas |
| `⌘K` | Focus active Composer (Bottom bar, Side Chat, or Page Mode) |
| `⌘B` / `⌘\` | Toggle Left Sidebar |
| `⌘⌥B` | Toggle Right Auxiliary Panel |
| `⌘L` (or `⌘⇧J`) | Toggle Chat Sidebar (Bottom Pill ↔ Right Sidebar) |
| `⌘⇧D` | Open Data Panel |
| `⌘⇧G` | Toggle Changes & Diff Panel |
| `⌘⇧A` | Jump to Next Canvas Needing Attention |
| `⌘S` (in Composer) | Stash Draft / Pop Stashed Draft |
| `↑` / `↓` (in Composer) | Recall Per-Canvas Prompt History |
| `⌃\`` or `⌃'` | Toggle PTY Terminal Pane |
| `⌘⇧I` | Toggle Performance HUD (FPS, App MB, Children MB) |
| `⌘N` / `⌘⇧N` | New Canvas / Open Canvas in New Window |
| `⌘O` | Attach Workspace Folder |
| `⌘1` / `⌘0` / `⌘=` / `⌘-` | Fit All / Actual Size (100%) / Zoom In / Zoom Out (or exit Page) |
| `⌘⇧L` | Tidy Tree Layout |
| `⌘A` | Select All Cards on Canvas |
| `Delete` / `Backspace` | Non-destructively delete selected card(s) (re-parents children) or arrow |
| `⌃Z` / `⌘Z` | Undo (canvas graph when not editing text; text undo when typing) |
| `⌃⇧Z` / `⌃Y` / `⌘⇧Z` | Redo |
| `Return` / Double-click card | Open selected card in Full-Page view (pinch > 2.40× also enters) |
| Double/Triple-click empty canvas | Spawn Inline AI Composer at clicked world point |
| 1-finger drag empty canvas | Marquee box selection (`⌘`/`⇧` for additive) |
| `Space` + drag / Middle drag / 2-finger scroll | Pan canvas; trackpad pinch or `⌘`/`⌥` + scroll zooms (10%–300%) |
| `⌘.` / `Esc` | Stop active stream / Cancel connect or inline mode / Exit Page / Deselect |

---

## 6. Build, Install & Verification Baseline

Run these exact commands in `/Users/bryantneil/Programming/Auth`:

```bash
cd /Users/bryantneil/Programming/Auth
swift build
./build.sh
/Applications/Auth.app/Contents/MacOS/Auth --self-test v5
/Applications/Auth.app/Contents/MacOS/Auth --self-test all
codesign --verify --deep --strict /Applications/Auth.app
```

**Latest Verified Baseline (after V4):**
- `swift build` — `Build complete! (21.54s)`, **0 errors, 0 warnings**.
- `./build.sh` — `Build complete! (63.99s)`, assembled & installed `/Applications/Auth.app` (with `AppIcon.icns` + bundled `auth-logo.jpg`).
- `/Applications/Auth.app/Contents/MacOS/Auth --self-test v3` — `PASS — 137 passed, 0 failed (v3)`.
- `/Applications/Auth.app/Contents/MacOS/Auth --self-test all` — `PASS — 526 passed, 0 failed (phase1, phase2, phase3, phase5, v2, v3)`.
- `codesign --verify --deep --strict /Applications/Auth.app` — exited with code `0` (`CODESIGN_OK`).

Available test targets via `--self-test <phase>`: `phase1`, `phase2`, `phase3`, `phase5`, `v2`, `v3`, `live` (spawns live ACP agents for end-to-end prompt smoke test), `all`.

---

## 7. Optional Future Backlog (Not Yet Implemented)

From the Phase 2 UX Polish section of the audit, everything in Waves 1–3 (`A1–A6`, `B1–B5`, `C1–C2`) is complete; only two optional enhancements remain unbuilt if desired later:
1. **C3 — Auto-Attach Multi-Select Pill in Composer:** Automatically reflect active multi-selection (`selectedBlockIds.count >= 2`) as an optional dismissible `<focused_cards>` chip when typing directly in Bottom Composer / Side Chat without needing to click the toolbar sparkle icon first.
2. **C4 — Persistent Named Branch Checkpoints:** Persist user-named canvas snapshots inside `CanvasDocument` or sidecar storage so experimental exploration branches can be restored even across app restarts.
