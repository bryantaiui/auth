# Auth V3 Master Upgrade & Performance Specification (`V3_UPGRADE_PLAN.md`)

> **Self-Contained Handoff Document.** Attach this file in a brand-new chat and an engineer / AI agent can implement every V3 feature, ProMotion 120Hz performance overhaul, native 2D TeX math engine, and canvas interaction upgrade in **Auth** from zero prior conversation context.
>
> **Do not touch `/Users/bryantneil/Programming/versace/`.** Auth is a completely independent native macOS SwiftUI + AppKit app at `/Users/bryantneil/Programming/Auth/`, installed to `/Applications/Auth.app`.

---

## Table of Contents

1. [Project Context, Toolchain & Live V2 Baseline Audit](#1-project-context-toolchain--live-v2-baseline-audit)
2. [Resource Efficiency Audit & Optimization (Item 2)](#2-resource-efficiency-audit--optimization-item-2)
3. [ProMotion 120Hz Zero-Frame-Drop Zoom & Pan Architecture (Item 5)](#3-promotion-120hz-zero-frame-drop-zoom--pan-architecture-item-5)
4. [Truly Unlimited Card Width & Height (Item 4)](#4-truly-unlimited-card-width--height-item-4)
5. [Canvas Multi-Selection, Marquee Box, AI Merge & Inline Creation (Items 1a, 1b, 1c)](#5-canvas-multi-selection-marquee-box-ai-merge--inline-creation-items-1a-1b-1c)
   - [5.1 One-Finger Drag Marquee Selection Box (1a)](#51-one-finger-drag-marquee-selection-box-1a)
   - [5.2 `⌘+Click` Multi-Select & Group Actions / Card Merging (1a & 1b)](#52-click-multi-select--group-actions--card-merging-1a--1b)
   - [5.3 Double/Triple-Click Anywhere on Canvas to Type & Spawn a Card In-Place (1c)](#53-doubletriple-click-anywhere-on-canvas-to-type--spawn-a-card-in-place-1c)
6. [Keyboard Delete & Full Multi-Step Undo / Redo (`⌃Z` & `⌘Z`) (Item 6)](#6-keyboard-delete--full-multi-step-undo--redo-z--z-item-6)
7. [Purely Visual Aesthetic Arrows Between Cards (Item 7)](#7-purely-visual-aesthetic-arrows-between-cards-item-7)
8. [Publication-Grade Native 2D TeX Math Typesetting Engine (Item 3)](#8-publication-grade-native-2d-tex-math-typesetting-engine-item-3)
9. [Direct Bottom-Bar → Right-Sidebar Chat Switcher with Draft Sync (Item 8)](#9-direct-bottom-bar--right-sidebar-chat-switcher-with-draft-sync-item-8)
10. [Data Model & Persistence Schema Updates](#10-data-model--persistence-schema-updates)
11. [File Map (Modified & New Files)](#11-file-map-modified--new-files)
12. [Phased Implementation Roadmap & Verification Gates](#12-phased-implementation-roadmap--verification-gates)
13. [Pitfalls & Non-Negotiable Constraints](#13-pitfalls--non-negotiable-constraints)

---

## 1. Project Context, Toolchain & Live V2 Baseline Audit

### What Auth Is Today (Post-V2)
**Auth** is a native macOS 14+ SwiftUI + AppKit 2D outward-branching AI canvas app connected to local **Antigravity** (`agy acp`) and **Claude** (`claude-agent-acp`) over ACP. V2 already implemented:
- Full-height auto-expanding cards + custom-height scrollable cards, AppKit `HitClippedView` for the Top Bar, persistent `UnifiedAgentModelPicker`, floating 8-swatch `CardFloatingToolbar`, full-canvas `CanvasContextBuilder` + delta tracking, decluttered Top Bar + Antigravity `⋮` menu, unified `RightAuxiliaryPane` (`Hub`, `Chat`, `Terminal`, Kaggle-style `Data`, `Split Canvas`), and multi-window `WindowSession`.

### Environment & Toolchain Constraints (Non-Negotiable)
| Item | Value / Constraint |
|---|---|
| Repo root | `/Users/bryantneil/Programming/Auth/` |
| Installed app | `/Applications/Auth.app` (via `./build.sh`, writable without `sudo`) |
| Persistence root | `~/Library/Application Support/Auth/` (`index.json`, `preferences.json`, `Canvases/<id>.json`, `Data/<id>/`, `Scratch/<id>/`) |
| Toolchain | Swift `6.0.3`, **Xcode Command Line Tools ONLY** (`/Library/Developer/CommandLineTools`, **NO `xcodebuild`**) |
| Dependencies | Pure SwiftPM (`swift-tools-version: 5.9`, macOS 14+), **ZERO third-party Swift packages**, **NO WKWebView/Electron bloat** |
| Preinstalled Math Fonts | Verified present in `/System/Library/Fonts/Supplemental/`: `STIXTwoMath.otf`, `STIXTwoText.ttf`, `STIXTwoText-Italic.ttf`, `STIXGeneral.otf`, `STIXSiz*` |
| Build & Test | `cd /Users/bryantneil/Programming/Auth && ./build.sh` (unsandboxed in agent shells), `/Applications/Auth.app/Contents/MacOS/Auth --self-test all`, `codesign --verify --deep --strict /Applications/Auth.app` |

---

## 2. Resource Efficiency Audit & Optimization (Item 2)

### Live Measured Baseline (Captured on User's Mac)
| Process | RSS Memory | CPU % | Notes |
|---|---|---|---|
| `Auth.app` (native SwiftUI/AppKit) | **~204 MB** | **~1.7%** | Already ~6× lighter than Electron apps |
| `agy` ACP child process | **~183 MB** | **0.0%** | Idle when no prompt streaming |
| Reference: `Claude.app` (Electron, running side-by-side) | **~1,210 MB** (8 procs) | **~160%** | Chromium renderer + helper overhead |

### 6 Concrete Resource Leaks / Wastes Found in V2 Audit & Exact Fixes

1. **Eager Dual-Agent Startup Wastes ~150–350 MB RAM (`AppDelegate.swift` → `controller.warmUpAgents()`):**
   - Currently, launching Auth spawns BOTH `agy acp` and `claude-agent-acp` immediately—even when the user only reads notes or uses one provider.
   - **Fix — Cached Catalogs + Lazy Spawn + Optional Idle Auto-Sleep:**
     - Persist each provider's last-fetched `AgentCatalog` (models + effort options) in `~/Library/Application Support/Auth/catalog_cache.json`.
     - On launch, load cached catalogs instantly (**0 MB child RAM, 0ms picker delay**).
     - Spawn an ACP subprocess **lazily** on first prompt, `Test Connection`, or explicit refresh.
     - Add optional **Idle Agent Sleep** (`Preferences.idleAgentSleepMinutes: Int = 15`, `0` = never): if an ACP worker has zero active turns for 15 minutes, gracefully terminate it (`agents.terminate(provider)`). On the next prompt, Auth transparently respawns it and restores full continuity via `loadSession` or `CanvasContextBuilder`!
     - Target idle footprint: **~65–100 MB total RAM**, **< 0.2% CPU**, **0% GPU**.

2. **Synchronous Main-Thread Directory Walk Inside Rendering (`RichInlineRenderer.swift:222–246`):**
   - `WorkspaceFileIndex.index(for:)` walks up to `20,000` files synchronously on the **main thread during SwiftUI view evaluation** every 20 seconds!
   - **Fix:** Make `index(for:)` strictly non-blocking: return the cached map immediately (or `[:]` on cache miss) and trigger an async background scan on `DispatchQueue.global(qos: .utility)` (debounced via an `inFlight: Set<String>` guard) that notifies via a lightweight revision counter only when complete.

3. **Unthrottled `.mouseMoved` Event Monitor (`CanvasGestureHost.swift:37, 53`):**
   - `TrackpadMonitorView` installs a local event monitor for `.mouseMoved` that fires on every single pixel of cursor motion across the entire window.
   - **Fix:** Remove `.mouseMoved` from `NSEvent.addLocalMonitorForEvents` completely! `scrollWheel` and `magnify` events already carry `event.locationInWindow`, so cursor tracking during idle mouse motion drops to **0.0% CPU**.

4. **Off-Screen / Occluded Window Animations & Polling:**
   - Observe `NSWindow.didChangeOcclusionStateNotification` in `AppDelegate`. When all Auth windows are hidden/minimized/occluded, pause any pulsing `StatusIndicator` animations and suspend `TerminalSessionModel.refreshCurrentDirectory`.

5. **Bounded Render Caches (`MarkdownRenderCache.swift`):**
   - All parsed Markdown, syntax-highlighted `AttributedString`s, and typeset math glyphs live in `NSCache` instances with explicit `countLimit` and `totalCostLimit` (`~12 MB` total ceiling) so macOS can automatically evict caches under memory pressure and long sessions never leak RAM.

6. **Built-In Lightweight Performance & Resource Monitor (`ResourceMonitor.swift` + Settings + Optional HUD `⌘⇧I`):**
   - Pure Mach `task_info(TASK_VM_INFO)` + `proc_pidinfo` sampler (updates only when the HUD or Settings → Performance tab is visible — **0% overhead when closed!**).
   - Displays: live **FPS** (verifying locked `120 FPS` on ProMotion), **Auth App RAM**, **Active ACP Worker RAM**, **CPU %**, **Active Card Count**, and a 1-click **"Sleep Idle Agents"** button.

---

## 3. ProMotion 120Hz Zero-Frame-Drop Zoom & Pan Architecture (Item 5)

### Why Zooming/Panning Currently Drops Below 60 FPS on ProMotion (Verified Root Causes)
On a 120Hz ProMotion MacBook Pro, every frame has an **8.33 ms** budget. Auditing `InfiniteCanvasView.swift`, `BlockCardView.swift`, and `MarkdownContentView.swift` exposed **6 exact frame-dropping bottlenecks executing on EVERY single zoom/pan tick**:

1. **Every Card Re-Evaluates & Re-Parses ALL Markdown/Regexes/Syntax Highlighting 120 Times/Sec:**
   - `InfiniteCanvasView.swift:34–42` passes `@ObservedObject var camera` AND `scale: v.scale` into every `BlockCardView`.
   - Every time `camera.viewport` mutates during pinch-zoom or pan, SwiftUI re-runs `BlockCardView.body` → `MarkdownContentView.body` → **`MarkdownParser.parse(markdown)`** → **`InlineMarkdown.render(...)`** (regex + `AttributedString(markdown:)`) → **`SyntaxHighlighter.highlight(...)`** across EVERY visible card! That costs **25–80 ms/frame**.
2. **`DotGrid` Redraws 4,000+ Ellipses Synchronously on CPU Every Frame (`InfiniteCanvasView.swift:276–297`):**
   - Nested `while` loop calling `path.addEllipse(...)` 2,000–5,000 times synchronously on the main thread every tick (**5–12 ms/frame** on Retina displays!).
3. **Dynamic SwiftUI `.shadow(radius: 14)` Re-Blurs Every Card on Every Scale Tick:**
   - `BlockCardView.swift:279` applies `.shadow(radius: isSelected ? 14 : 6)` on every card, forcing Metal/CoreAnimation to recompute alpha-channel Gaussian shadows at every intermediate zoom scale.
4. **Per-Card `.scaleEffect(v.scale)` + `.offset(...)` Re-Triggers SwiftUI Layout & Vector Glyph Re-Rasterization:**
   - Scaling each card individually inside `ForEach` forces SwiftUI to diff every card's modifier chain and forces CoreText to re-rasterize glyphs at every fractional scale (`1.01`, `1.02`, `1.03`, …).
5. **Resize Handle Geometry Re-Computes on Every Zoom Tick (`BlockCardView.swift:283–308`):**
   - `let s = max(scale, 0.2)` inside `resizeHandles` forces all 8 resize handle overlays to invalidate layout on every zoom frame.
6. **Uncoalesced Trackpad Events & Repeated `DispatchWorkItem` Allocations:**
   - Trackpad `scrollWheel` / `magnify` events can fire faster than or misaligned with vblank, mutating `@Published viewport` multiple times per frame and allocating a new `DispatchWorkItem` in `scheduleViewportSave()` on every single tick!

### The V3 Locked-120Hz ProMotion Architecture

#### Fix 1 — Single GPU World Transform Layer (`CanvasWorldTransformView`)
- **NEVER pass `camera: CanvasCamera` or live `scale: Double` into `BlockCardView`!**
- Instead, render ALL visible cards at **native 1.0× world coordinates** (`position` via `.offset(x: block.position.x, y: block.position.y)`) inside ONE world container `ZStack(alignment: .topLeading)`, and apply the camera transform ONCE on the parent container:
  ```swift
  worldLayer
      .scaleEffect(v.scale, anchor: .topLeading)
      .offset(x: v.offsetX, y: v.offsetY)
  ```
  (Or even faster: an AppKit-backed `CALayer` / `CATransform3D` transform host `WorldTransformContainer` so pan & zoom mutate ONLY a single `CALayer.sublayerTransform` inside `CATransaction.setDisableActions(true)` — **0.02 ms**, bypassing SwiftUI body re-evaluation completely during continuous gestures!)
- Make `BlockCardView` conform to `Equatable` (comparing `block`, `isSelected`, `isOnActivePath`, `childCount`, `isInteracting`, `isZooming` — **NOT** `viewport` or `scale`!) and apply `.equatable()`.
- Move `camera.updateCardHeight` to a plain non-`ObservableObject` closure/callback (`onHeightMeasured: (UUID, CGFloat) -> Void`) so `BlockCardView` does NOT subscribe to `camera.objectWillChange`!
- Keep resize handles fixed in world space (or update inverse-scale thickness lazily only when `!camera.isActivelyZooming`).

#### Fix 2 — Memoized Markdown, Inline, Syntax & Math Cache (`MarkdownRenderCache.swift`)
- Create thread-safe `MarkdownRenderCache` backed by `NSCache`:
  - `parsedBlocks(for markdown: String) -> [MDBlock]`
  - `inlineAttributed(text: String, size: CGFloat, workspace: String?, isDark: Bool) -> AttributedString`
  - `highlightedCode(code: String, language: String?, isDark: Bool) -> AttributedString`
  - `typesetMath(tex: String, size: CGFloat, display: Bool, isDark: Bool) -> TypesetMathResult`
- In `MarkdownContentView`, `MDBlockView`, and `CodeBlockView`, look up from `MarkdownRenderCache` — during pan, zoom, drag, or selection changes, parsing cost drops from **~40 ms → 0.00 ms**!

#### Fix 3 — GPU-Accelerated Zero-CPU `DotGrid` (`DotGridLayer.swift`)
- Replace the 4,000-ellipse `Canvas` loop with an **AppKit `CALayer` tiled pattern** (or macOS 14+ Metal `Shader` / single 1-tile `CGColor(patternSpace:)`):
  - Pre-render ONE tiny `spacing × spacing` Retina tile containing 1 single dot (rebuilt only when `spacing` or appearance changes by > `0.25pt`).
  - Fill the entire viewport in ONE GPU draw call (`CATiledLayer` / `CALayer.backgroundColor = patternColor` shifted via `CGContext.patternPhase` or a `CAReplicatorLayer` / 10-line Metal fragment shader).
  - Cost per 120Hz frame: **< 0.1 ms** (down from 8–12 ms!).

#### Fix 4 — Fast GPU Shadows & Active-Zoom Crisp Rasterization
- Replace SwiftUI `.shadow(radius: 14)` on `BlockCardView` with an explicit rounded-rect shadow layer (`CardShadowBackground: NSViewRepresentable` setting `layer.shadowPath = CGPath(roundedRect:...)`), which macOS WindowServer composites directly on the GPU without per-pixel alpha blurring.
- Track `camera.isActivelyZooming: Bool` (true on `magnify` `.began`/`.changed`, flips to `false` 120ms after `.ended`):
  - During active continuous pinch-zoom on cards with dense Markdown, optionally set `layer.shouldRasterize = true` (`rasterizationScale = window.backingScaleFactor * min(scale, 2.0)`) so GPU scales cached textures at **locked 120 FPS**, then immediately flip `shouldRasterize = false` on settle so every glyph snaps razor-sharp!

#### Fix 5 — ProMotion Display-Link Gesture Coalescing (`CanvasDisplaySync.swift`)
- Use `CVDisplayLink` / `NSScreen.displayLink(target:selector:)` (macOS 14 native `CADisplayLink` via `NSView.displayLink(target:selector:)`, which automatically matches ProMotion **120Hz** on MacBook Pro and **60Hz** on external displays!).
- Accumulate raw `scrollWheel` pan deltas and `magnify` zoom deltas into pending variables in `TrackpadMonitorView`, and flush them **at most once per display vblank** (`preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)`).
- Replace per-tick `DispatchWorkItem` churn in `scheduleViewportSave()` with a single coalesced `Timer` / deadline check that only writes after 500ms of gesture stillness.

#### Fix 6 — Precomputed View Derivations
- Stop recomputing `Dictionary(grouping: doc.blocks.compactMap(\.parentId), ...)` and `lineage` inside `InfiniteCanvasView.body` on every viewport frame — memoize `childCounts` and `byId` per `(doc.id, doc.updatedAt, doc.blocks.count)`!

---

## 4. Truly Unlimited Card Width & Height (Item 4)

### Verified Current Blocker
In `Sources/AuthCore/Layout/TreeLayoutEngine.swift` (lines 9–13):
```swift
static let minCardWidth: CGFloat = 260
static let maxCardWidth: CGFloat = 1100   // ← Artificial cap!
static let minCardHeight: CGFloat = 140
static let maxCardHeight: CGFloat = 1400  // ← Artificial cap!
```

### Exact Fix
1. **Remove Upper Size Limits Completely (`TreeLayoutEngine.swift`):**
   - Keep only tiny usability minimums so a card can never invert or collapse to zero:
     ```swift
     static let minCardWidth: CGFloat = 160
     static let minCardHeight: CGFloat = 96
     /// Only a finite safety ceiling against CGFloat.infinity / CoreGraphics overflow — effectively unlimited.
     static let finiteSanityLimit: CGFloat = 100_000
     ```
   - Update `width(for:)`, `customHeight(for:)`, `resized(...)`, `resized2D(...)`, and `WorkspaceController+Navigation.swift` (`resizeBlock`) to clamp only to `minCardWidth ... finiteSanityLimit` and `minCardHeight ... finiteSanityLimit` (no `1100` or `1400` ceiling!).
2. **Wider Zoom Range for Huge Cards (`CanvasModels.swift`):**
   - Update `ViewportState.minScale` from `0.25` → **`0.10`** (10% overview for giant cards & huge canvases) and `ViewportState.maxScale` from `1.80` → **`3.00`** (300% deep zoom).
   - Adjust pinch-to-enter-Page trigger so zooming comfortably up to `2.2×` works smoothly on the canvas without accidentally triggering Page Mode; only sustained deliberate pinch-in past `2.4×` (or double-clicking a card / pressing `Return`) enters Page Mode.
3. **Update Self-Tests (`SelfTestPhaseD.swift` & `SelfTestPhaseV2.swift`):**
   - Update any legacy test asserting `maxCardWidth == 1100` or `maxCardHeight == 1400` to assert unlimited positive resizing (e.g., `2500×3200` preserves exact width & height without clamping!) while still guarding minimum size and `NaN`/infinite inputs.

---

## 5. Canvas Multi-Selection, Marquee Box, AI Merge & Inline Creation (Items 1a, 1b, 1c)

### 5.1 One-Finger Drag Marquee Selection Box (1a)

#### Interaction Ergonomics (macOS Native Standard — Figma / Freeform / Finder)
- **Two-finger trackpad scroll** already pans the infinite canvas smoothly (`CanvasGestureHost`).
- Therefore, **one-finger click-and-drag on empty canvas background** is freed up for **Marquee Box Selection** (dragging from Point A to Point B draws a translucent selection rectangle)!
- For mouse-only users who want to drag-pan: **Space + Left-Drag** or **Middle-Mouse Drag** pans the canvas smoothly (with open/closed hand cursor feedback).
- **Modifier behavior during Marquee:**
  - Plain one-finger drag on empty canvas: replaces `selectedBlockIds` with all cards whose world bounding rect intersects the marquee rect.
  - **`⌘` + drag** or **`⇧` + drag**: **adds/unions** cards inside the marquee with the existing `selectedBlockIds`!
- **Visual Design (`MarqueeSelectionOverlay`):**
  - Drawn in screen space using exact start/current screen points: `RoundedRectangle(cornerRadius: 3)` filled with `Theme.accent.opacity(0.10)` and stroked with `Theme.accent.opacity(0.75)` (`1.25pt`).
  - Cards inside the marquee highlight immediately with the selected border as the box sweeps over them (live feedback at 120Hz!).

### 5.2 `⌘+Click` Multi-Select & Group Actions / Card Merging (1a & 1b)

#### Selection State Upgrade (`WindowSession.swift`)
- Replace single `selectedBlockId: UUID?` with:
  ```swift
  @Published var selectedBlockIds: Set<UUID> = []
  @Published var primarySelectedBlockId: UUID? = nil
  @Published var selectedConnectorId: UUID? = nil

  /// Compatibility accessor: returns the primary selected block when at least one is selected.
  var selectedBlockId: UUID? {
      get { primarySelectedBlockId ?? selectedBlockIds.first }
      set {
          if let id = newValue {
              selectedBlockIds = [id]
              primarySelectedBlockId = id
              selectedConnectorId = nil
          } else {
              selectedBlockIds.removeAll()
              primarySelectedBlockId = nil
          }
      }
  }
  ```
- **Click Rules (`BlockCardView.swift`):**
  - **Plain Click:** Selects ONLY `[block.id]` (except if `block.id` is already in `selectedBlockIds` and the user immediately drags → drags the entire selected group!).
  - **`⌘+Click`** (or `⇧+Click`): Toggles `block.id` in/out of `selectedBlockIds`! If removing `primarySelectedBlockId`, promotes another remaining selected card as primary.
  - **`⌘A`** (when canvas focused, not editing text): Selects all blocks on the active canvas.
  - **Esc:** Clears `selectedBlockIds` and `selectedConnectorId`.

#### Multi-Card Floating Action Bar (`MultiSelectFloatingToolbar.swift`)
Whenever `selectedBlockIds.count >= 2` (and not actively dragging), float a sleek glassmorphic pill centered above the bounding box of all selected cards showing:
- Selection badge: **`N selected`** (compact muted pill)
- **1. Merge Cards (`arrow.triangle.merge` — opens compact 2-option popover):**
  - **AI Merge & Synthesize (Primary):**
    - Optional 1-line instruction field (placeholder: `"Synthesize into one cohesive card…"`), toggle: **`Keep original cards`** (default ON) vs **`Replace originals`** (removes originals cleanly; 100% undoable with `⌃Z` / `⌘Z`!).
    - Spawns a new `BlockNode` positioned neatly to the right (or centered below) of the selected group, feeds all selected cards in chronological/spatial order inside `<merge_sources>` to the active agent (Antigravity or Claude), and streams the synthesized answer live!
    - Also draws optional subtle visual/structural links or places the merged card cleanly so the flow is obvious.
  - **Quick Combine (Instant, Zero AI Call):**
    - Immediately creates a single combined card concatenating the selected cards' prompts & Markdown responses under clean `##` headings (undoable!).
- **2. Ask AI About Selection (`sparkles`):**
  - Focuses the bottom/sidebar composer in **"Using N selected cards as focus"** mode (e.g., *"Compare these 3 ideas"*, *"Find bugs across these 2 cards"*), highlighting the selected cards prominently in `<focused_cards>` inside the prompt!
- **3. Batch Color Swatches (8 live color circles):**
  - One click tints ALL selected cards at once (single undo step!).
- **4. Layout / Align Menu (`align.horizontal.left`):**
  - `Align Left`, `Align Top`, `Arrange Horizontal Row`, `Stack Vertical Column`, `Match Width` (all in 1 undo step!).
- **5. Group Move (Built into Drag):**
  - Dragging ANY card in `selectedBlockIds` moves ALL selected cards simultaneously with identical `(dx, dy)` delta (1 undo step on drag end!).
- **6. Copy Selected as Markdown (`doc.on.doc`)** & **Fork Selection to New Canvas (`arrow.triangle.branch`)**.
- **7. Delete Selected (`trash`):**
  - Deletes all selected cards cleanly (1 undo step — `⌃Z` / `⌘Z` restores everything!).

### 5.3 Double/Triple-Click Anywhere on Canvas to Type & Spawn a Card In-Place (1c)

#### User Requirement
Clicking 2–3 times on any empty spot on the canvas opens a prompt input right at that exact spot so the user can type directly to the AI and spawn the card right there.

#### Exact Behavior (`InlineCanvasComposer.swift`)
1. **Trigger:**
   - Detect `clickCount >= 2` (handles both double-click and triple-click cleanly without double-triggering!) on empty canvas background (not on a card, not on a connector, not during a marquee drag).
   - Convert the screen click point to exact world coordinates: `worldPoint = TreeLayoutEngine.screenToWorld(screenPoint, camera.viewport)`.
   - Set `session.inlineDraft = InlineCanvasDraft(worldPosition: worldPoint)` (centered horizontally on `worldPoint.x - defaultCardWidth/2` and vertically near `worldPoint.y - 40` so the card appears right under your pointer!).
2. **In-Place Floating Card UI:**
   - Styled identically to a live `BlockCardView` (width `360pt`, rounded card surface, accent border ring, soft shadow) anchored at `draft.worldPosition` on the canvas!
   - Contains:
     - Auto-focused `ComposerTextView` (`placeholder: "Ask Antigravity or Claude right here…"`) ready for immediate typing.
     - Compact `UnifiedAgentModelPicker` (persistent, stays open on clicks!).
     - Send button (`↩`) + Cancel (`Esc`).
3. **Submission (`session.submitInlinePrompt`):**
   - Creates the new `BlockNode` with **`position = draft.worldPosition`** and **`isManuallyPositioned = true`** (bypassing `TreeLayoutEngine.positionForNewRoot`!), clears `session.inlineDraft = nil`, selects the new card, and streams the AI response right in that exact spot (with full-canvas context!).
   - Pushes an undo entry before creation so `⌃Z` / `⌘Z` can undo it cleanly.
4. **Dismissal:**
   - Pressing `Esc` cancels and closes `inlineDraft`.
   - Single-clicking empty canvas elsewhere closes `inlineDraft` if empty (or submits/keeps if user clicks inside it).

---

## 6. Keyboard Delete & Full Multi-Step Undo / Redo (`⌃Z` & `⌘Z`) (Item 6)

### Keyboard Delete (`⌫` Backspace / `⌦` Forward Delete)
In `AppDelegate.swift` (`installKeyMonitor()`):
- When `!editingText && !terminalFocused && !composing && !s.isPaletteOpen && !s.isPageMode && s.inlineDraft == nil`:
  - **`keyCode == 51` (Delete / Backspace) or `keyCode == 117` (Forward Delete)** with no Command/Option/Control modifiers:
    - If `s.selectedConnectorId != nil`: delete the selected aesthetic arrow (undoable!).
    - Else if `!s.selectedBlockIds.isEmpty`: delete the selected card(s) via `s.deleteSelectedBlocks()` (no modal confirmation dialog — instant deletion with a non-intrusive toast: `"Deleted 2 cards · ⌃Z or ⌘Z to undo"`).
    - **Subtree safety choice:** When deleting a single card that has children, either delete only the selected card(s) and re-parent orphaned children cleanly (preserving the user's other cards!) OR delete the subtree — **Recommended default for keyboard `Delete`:** remove the selected block(s) and cleanly detach/promote any non-selected direct children (`child.parentId = deletedBlock.parentId`), while keeping `"Delete Block & Descendants"` in the right-click menu! That way pressing `Delete` on a middle card never unexpectedly nukes an entire branch, AND `⌃Z` / `⌘Z` restores the exact previous state either way!

### Full Per-Canvas Undo / Redo Engine (`Sources/AuthCore/State/CanvasUndoManager.swift`)
- **Why custom per-canvas snapshot stack instead of fragile `NSUndoManager` closures:**
  - `BlockNode` and `CanvasConnector` are pure value-type `struct`s with Swift copy-on-write strings (`responseMarkdown` buffers share heap storage across snapshots — 50 snapshots of a 30-card canvas use `< 150 KB` RAM!).
  - Zero stale pointer bugs across multi-window sessions!
- **Structure:**
  ```swift
  struct CanvasSnapshot: Equatable, Sendable {
      var label: String                     // e.g. "Delete Card", "Move 3 Cards", "Merge Cards", "Add Arrow"
      var blocks: [BlockNode]
      var connectors: [CanvasConnector]
  }

  @MainActor
  final class CanvasUndoStack {
      private(set) var undoStack: [CanvasSnapshot] = []
      private(set) var redoStack: [CanvasSnapshot] = []
      static let maxDepth = 50
  }
  ```
- **Owned per `canvasId` in `WorkspaceController`** (`var undoStacks: [UUID: CanvasUndoStack] = [:]`) so Undo works seamlessly across windows & split panes!
- **Every Action That Pushes an Undo Snapshot:**
  1. Delete card(s) / Delete subtree (`deleteBlocks`, `deleteBlock`)
  2. Move single or multiple cards (captured once on drag start, pushed on drag end if moved > 0.5pt)
  3. Resize card (captured once on resize start, pushed on resize end)
  4. Reset card size
  5. Change card color / batch color / branch color
  6. Merge cards / Quick combine
  7. Create / edit / style / delete aesthetic arrow (`CanvasConnector`)
  8. Tidy Tree layout / Align & Distribute
  9. Spawn card (allows undoing an accidental card spawn — cancels streaming cleanly if still active!)
- **Keyboard Shortcuts (Both `⌃Z` AND `⌘Z`!):**
  - When `!editingText && !terminalFocused && !composing`:
    - **`⌃Z`** (`mods == [.control]`, key `"z"`) → `s.undoCanvas()`
    - **`⌘Z`** (`mods == [.command]`, key `"z"`, also Edit → Undo menu item) → `s.undoCanvas()`
    - **`⌃⇧Z`**, **`⌃Y`**, or **`⌘⇧Z`** (also Edit → Redo menu item) → `s.redoCanvas()`
  - When `editingText == true` (inside composer/rename field): `⌘Z` / `⌘⇧Z` pass straight through to `NSTextView`'s native text undo!
  - When `terminalFocused == true`: `⌃Z` passes straight through to the zsh PTY (SIGTSTP)!
  - Every Undo/Redo flashes a subtle toast: `"Undid Delete 2 Cards"` / `"Redid Delete 2 Cards"` and persists the restored document immediately!

---

## 7. Purely Visual Aesthetic Arrows Between Cards (Item 7)

### User Requirement
Draw visual arrows from one card to another strictly for aesthetics and visual flow understanding — **ZERO effect on AI context, session routing, or tree layout**.

### Data Model (`CanvasModels.swift`)
```swift
enum ConnectorAnchor: String, Codable, CaseIterable, Sendable {
    case auto, top, right, bottom, left

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ConnectorAnchor(rawValue: raw) ?? .auto
    }
}

enum ConnectorLineStyle: String, Codable, CaseIterable, Sendable {
    case dashed, solid

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ConnectorLineStyle(rawValue: raw) ?? .dashed
    }
}

/// Purely aesthetic visual arrow between two cards. Ignored by AI context & tree layout.
struct CanvasConnector: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var fromBlockId: UUID
    var toBlockId: UUID
    var fromAnchor: ConnectorAnchor = .auto
    var toAnchor: ConnectorAnchor = .auto
    var color: CardColor = .default
    var style: ConnectorLineStyle = .dashed
    var label: String? = nil
    var createdAt: Date = Date()
}
```
- Add `var connectors: [CanvasConnector] = []` to `CanvasDocument` (tolerant decoding defaults to `[]`).
- **Hard Non-Functional Guarantee:** Neither `CanvasContextBuilder` nor `TreeLayoutEngine` reads `doc.connectors`.

### Intuitive Arrow Drawing & Editing UX
1. **Two Effortless Ways to Draw an Arrow:**
   - **Way A — Direct Card Port Drag (Visual & Instant):**
     - Hovering a card reveals 4 tiny subtle port circles (`8pt` diameter, subtle translucent fill + accent border) on the Top, Bottom, Left, and Right edges (positioned cleanly away from the `+` Branch button so they never collide).
     - Dragging from any port starts a **live draft arrow** (`session.draftConnector`) curving smoothly toward the pointer with a crisp arrowhead!
     - Hovering over any target card magnetically snaps the arrowhead to the target card's nearest edge port (with a gentle accent halo on the target card). Releasing commits the `CanvasConnector` (pushing an undo checkpoint!).
   - **Way B — Floating Toolbar `Connect` Icon (`arrow.up.right`):**
     - Clicking `Connect` on `CardFloatingToolbar` enters quick-connect mode (`"Click another card to draw an arrow · Esc to cancel"`). Clicking the destination card draws the arrow with `.auto` smart anchors!
2. **Smart Auto-Anchoring & Smooth Geometry (`ConnectorGeometry.swift`):**
   - For `.auto` anchors, automatically pick the closest facing sides between `fromRect` and `toRect` (e.g., Right→Left when side-by-side, Bottom→Top when stacked vertically) so arrows NEVER awkwardly cut through cards as you move cards around!
   - Smooth cubic Bézier curve whose tangent departs perpendicularly from the source edge and arrives cleanly into the destination edge with a crisp filled triangle/chevron arrowhead pointing along the exact arrival tangent!
   - Visually distinct from structural tree parent→child edges: structural edges remain clean solid hairline curves without arrowheads; aesthetic arrows default to a refined dashed (or user-toggled solid) curve with a crisp arrowhead and optional tint color.
3. **Click-to-Select, Style & Delete Arrows (`ConnectorFloatingToolbar.swift`):**
   - Hit-test clicks within `8pt` of any rendered connector Bézier curve (sampled 24-segment polyline distance test in world coordinates — pure math, instant!).
   - Selecting an arrow highlights it and floats a compact pill at its midpoint:
     - 8 color swatch dots
     - `Dashed / Solid` toggle icon
     - `Flip Direction` (`arrow.left.arrow.right`)
     - Optional short label editor (`tag` icon — e.g., `"implies"`, `"vs."`, `"step 2"`)
     - `Delete` (`trash`, or press `Delete` key; undoable with `⌃Z` / `⌘Z`!)
   - Deleting a card automatically removes any connectors whose `fromBlockId` or `toBlockId` was deleted (and Undo restores them intact!).

---

## 8. Publication-Grade Native 2D TeX Math Typesetting Engine (Item 3)

### Why V2 Math Looks Sloppy & How V3 Achieves True KaTeX / LaTeX Quality
V2's `InlineMath` converts LaTeX to flat 1D Unicode (`\frac{a}{b}` → `a/b`, `\int_a^b` → `∫ₐᵇ`, no display blocks, no matrices, no stacked fractions, no radical bars, wrong font).

**V3 Solution — Native Pure-Swift / CoreText / CoreGraphics 2D Math Typesetter using macOS Built-In `STIXTwoMath.otf`:**
- Zero `WKWebView` overhead (0 extra processes, 0 MB Chromium RAM, instant 120Hz vector crispness, zero flash-of-unstyled-content!).
- Loads macOS's preinstalled **`STIXTwoMath`** (display/operators/symbols) + **`STIXTwoText` / `STIXTwoText-Italic`** (italic variables & upright functions like `sin`, `log`, `lim`) via `CTFontCreateWithName` with graceful fallback to `STIXGeneral` / system serif.

### Full Architecture (`Sources/AuthCore/Views/Markdown/Math/`)

1. **Block-Level Display Math in `MarkdownParser.swift`:**
   - Add `case mathBlock(String)` to `MDBlock`.
   - Recognize fenced display math blocks cleanly:
     - Multi-line or single-line `$$ ... $$`
     - Multi-line or single-line `\[ ... \]`
     - Standalone `\begin{aligned} ... \end{aligned}`, `\begin{align*} ... \end{align*}`, `\begin{equation} ... \end{equation}`, `\begin{cases} ... \end{cases}` blocks.
   - Safe on streaming partial input: an unclosed `$$` renders gracefully as live math/text without crashing.

2. **Recursive-Descent LaTeX AST & Parser (`MathAST.swift`, `MathParser.swift`):**
   Supports all standard math used in Calculus, Linear Algebra, Discrete Math, Statistics, and CS:
   - `MathNode` cases:
     - `.symbol(String, style: MathFontStyle)` (italic variables, upright digits/operators/functions `\sin, \cos, \tan, \ln, \log, \lim, \max, \min, \det, \gcd`, `\mathbb{R,N,Z,Q,C,E,P}`, `\mathcal{...}`, `\mathbf{...}`, `\text{...}`)
     - `.row([MathNode])`
     - `.fraction(num: MathNode, den: MathNode, barThickness: CGFloat)` (`\frac`, `\dfrac`, `\tfrac`, `\binom` with `barThickness = 0` wrapped in stretchy parens)
     - `.script(base: MathNode, sup: MathNode?, sub: MathNode?, limitsStyle: Bool)` (true simultaneous 2D superscript + subscript `x_i^2`, AND stacked above/below limits for `\sum_{i=1}^{n}`, `\prod`, `\int_a^b`, `\lim_{x\to 0}`, `\bigcup`, `\bigcap` in display mode!)
     - `.radical(index: MathNode?, radicand: MathNode)` (`\sqrt{...}`, `\sqrt[n]{...}`)
     - `.delimited(left: String, body: MathNode, right: String)` (`\left( ... \right)`, `\left[ ... \right]`, `\left\{ ... \right\}`, `\left| ... \right|`, `\left\| ... \right\|`, `\left\langle ... \right\rangle`, `\left. ... \right|_a^b`)
     - `.matrix(kind: MatrixKind, rows: [[MathNode]])` (`pmatrix`, `bmatrix`, `vmatrix`, `Bmatrix`, `Vmatrix`, `matrix`, `cases`, `aligned`, `align*`, `gathered`, `array` with `&` column alignment and `\\` row breaks!)
     - `.accent(kind: MathAccent, body: MathNode)` (`\vec`, `\hat`, `\widehat`, `\bar`, `\overline`, `\underline`, `\tilde`, `\dot`, `\ddot`, `\overbrace`, `\underbrace`)
     - `.space(CGFloat)` (`\,`, `\;`, `\quad`, `\qquad`, `\!`)

3. **TeX Box-Model 2D Typesetter (`MathTypesetter.swift`):**
   - Computes an immutable `MathBox` tree where every node has exact `(width, ascent, descent)` around the mathematical axis (`axisHeight ≈ 0.25 * fontSize`):
     - **Fractions:** Numerator centered above `axisHeight + gap`, crisp `0.06em` horizontal bar (vinculum) spanning `max(num.w, den.w) + 0.16em`, denominator centered below `axisHeight - gap`, recursive style shrinking (`display → text → script → scriptscript`).
     - **Radicals:** Draws a crisp CoreGraphics vector radical hook (exact TeX proportions) + horizontal overbar spanning the entire radicand width, with optional degree `n` tucked neatly in the upper-left pocket!
     - **Stretchy Delimiters:** Draws smooth vector curves for tall `( )`, `[ ]`, `{ }`, `| |`, `‖ ‖`, `⟨ ⟩` sized precisely to `body.ascent + body.descent + padding`!
     - **Matrices & Aligned Equations:** Computes exact per-column widths and per-row ascents/descents; right/left alternates for `aligned` (`&=` aligns cleanly!), left-aligned with giant `{` for `cases`!
     - **Proper TeX Spacing:** Automatic thin/medium/thick math spacing around binary operators (`+`, `-`, `×`, `·`), relations (`=`, `≤`, `≥`, `∈`, `→`), and punctuation!
   - Renders `MathBox` into a crisp Retina `CGContext` (or SwiftUI `Canvas` / cached Retina `NSImage`) cached in `MarkdownRenderCache` keyed by `(tex, fontSize, display, isDark)`.

4. **Seamless Display & Inline Integration (`MathBlockView.swift` & `RichInlineRenderer.swift`):**
   - **Display Math (`MDBlock.mathBlock`):** Centered in a clean subtly tinted rounded container (horizontal scroll if wider than the card, hover button to `Copy LaTeX`!).
   - **Inline Math (`$...$` / `\(...\)`):**
     - Simple flat expressions (`$x$`, `$O(n \log n)$`, `$a \le b$`) render inline with authentic `STIXTwoText-Italic` / `STIXTwoMath` typography and proper TeX operator spacing.
     - Complex 2D inline expressions (containing `\frac`, `\sqrt`, `\sum`, `\int`, `\binom`, `\vec`, simultaneous `_` and `^`) render via `MathTypesetter` into a crisp baseline-aligned Retina `Image` embedded right inside `RichInlineText` (`Text(Image(nsImage: ...)).baselineOffset(-box.descent)`) so even inline $\frac{\Delta y}{\Delta x}$ and $\sqrt{x^2+1}$ look genuinely publication-grade!

---

## 9. Direct Bottom-Bar → Right-Sidebar Chat Switcher with Draft Sync (Item 8)

### User Requirement
Make it possible to open the Right-Sidebar Chat directly from the bottom chat bar—without having to reach up to the top-right sidebar icon!

### Exact UX & Implementation (`PromptComposerView.swift`, `InfiniteCanvasView.swift`, `WindowSession.swift`, `RightChatPane.swift`)
1. **Shared Draft Text on `WindowSession`:**
   - Add `@Published var composerDraftText: String = ""` on `WindowSession` so typing half a prompt in the bottom bar and clicking **"Side Chat"** transfers your exact draft text instantaneously into the Right Chat Sidebar (and vice versa when undocking back to the bottom bar!).
2. **Prominent, Unmistakable `"Side Chat"` Button Directly Inside the Bottom Composer:**
   - In `PromptComposerView` (used by BOTH `CanvasBottomComposer` AND `EmptyCanvasComposer`!):
     - Add an optional `onToggleDock: (() -> Void)?` + `dockButtonLabel: String?` parameter.
     - Render a crisp pill button right inside the composer's bottom action bar (to the left of the Send button, always visible when `!session.isEmbedded` and `!session.isPageMode`):
       - **In Bottom Bar mode:** `[ ◫ Side Chat ]` (`sidebar.right` icon + `"Side Chat"` label, compact pill with hover fill, tooltip `"Open Chat in Right Sidebar (⌘⇧J)"`).
       - Clicking it immediately calls `session.setChatDockMode(.rightSidebar)` (which opens `RightAuxiliaryPane` directly to `.chat` and focuses the sidebar composer!).
       - **In Right Chat Sidebar mode (`RightChatPane`):** Reciprocal `[ ⌄ Bottom ]` (`dock.arrow.down.rectangle` icon + `"Bottom"` label) right inside the sidebar composer footer to pop back down to the bottom bar in 1 click!
   - Also keep the button visible on `EmptyCanvasComposer` so even on a brand-new empty canvas, 1 click from the center/bottom composer opens Side Chat immediately.

---

## 10. Data Model & Persistence Schema Updates

All changes in `Sources/AuthCore/Models/CanvasModels.swift` MUST maintain **100% backward compatibility** via `decodeIfPresent`:

| Struct | New / Changed Fields | Default / Behavior | Notes |
|---|---|---|---|
| `CanvasDocument` | `connectors: [CanvasConnector]` | `[]` | Purely aesthetic arrows; tolerant decode |
| `CanvasConnector` | `id`, `fromBlockId`, `toBlockId`, `fromAnchor`, `toAnchor`, `color`, `style`, `label`, `createdAt` | `.auto`, `.dashed`, `.default` | Ignored by AI context & tree layout |
| `ViewportState` | `minScale = 0.10`, `maxScale = 3.00` | `1.0` | Allows zooming far out on giant cards |
| `TreeLayoutEngine` | Remove `maxCardWidth` & `maxCardHeight` caps | `minCardWidth = 160`, `minCardHeight = 96` | Unlimited positive width & height |
| `Preferences` | `idleAgentSleepMinutes: Int` | `15` | Auto-sleep idle ACP workers (`0` = disabled) |
| `Preferences` | `showPerformanceHUD: Bool` | `false` | Toggles lightweight FPS/RAM/CPU HUD (`⌘⇧I`) |
| `CatalogCache` (new file) | `~/Library/Application Support/Auth/catalog_cache.json` | `{}` | Instant picker population without eager ACP spawn |

---

## 11. File Map (Modified & New Files)

### Modified Files
- `Sources/AuthCore/Models/CanvasModels.swift` — `CanvasConnector`, `ConnectorAnchor`, `ConnectorLineStyle`, `CanvasDocument.connectors`, `ViewportState` wider zoom bounds, `Preferences.idleAgentSleepMinutes` & `showPerformanceHUD`.
- `Sources/AuthCore/Layout/TreeLayoutEngine.swift` — remove upper width/height caps (`minCardWidth = 160`, `minCardHeight = 96`, `finiteSanityLimit = 100_000`).
- `Sources/AuthCore/State/CanvasCamera.swift` — add `isActivelyZooming: Bool`, display-link coalescing support, reduce unnecessary `@Published` churn.
- `Sources/AuthCore/State/WindowSession.swift` — `selectedBlockIds: Set<UUID>`, `primarySelectedBlockId`, `selectedConnectorId`, `inlineDraft`, `draftConnector`, `composerDraftText`, group move, align/distribute, AI merge & quick combine, connector CRUD, `undoCanvas()` / `redoCanvas()`.
- `Sources/AuthCore/State/WorkspaceController.swift` — per-canvas `undoStacks: [UUID: CanvasUndoStack]`, cached catalog load/save, lazy ACP spawn + idle agent sleep timer, connector cleanup on block deletion, non-destructive delete-with-reparent option.
- `Sources/AuthCore/State/WorkspaceController+Navigation.swift` — unlimited `resizeBlock`, `moveBlocks` (multi-drag), `alignSelectedBlocks`, `mergeSelectedBlocks`.
- `Sources/AuthCore/ACP/AgentManager.swift` — support preloaded `AgentCatalog` cache, lazy startup, `lastActivityAt` tracking per provider for idle sleep.
- `Sources/AuthCore/App/AppDelegate.swift` — keyboard `Delete`/`Backspace` handler, **`⌃Z` + `⌘Z` Undo** & **`⌃⇧Z` / `⌃Y` / `⌘⇧Z` Redo**, `⌘A` Select All, `⌘⇧I` Performance HUD, window occlusion observer, lazy agent startup (replace eager `warmUpAgents()`).
- `Sources/AuthCore/Views/Canvas/CanvasGestureHost.swift` — remove `.mouseMoved` monitor (0% idle cursor CPU), add `CADisplayLink` VSync gesture coalescing, Space+drag / middle-mouse hand-pan detection.
- `Sources/AuthCore/Views/Canvas/InfiniteCanvasView.swift` — GPU single-transform world container (`Equatable` cards decoupled from `camera`/`scale`), GPU-tiled `DotGrid`, one-finger drag marquee box selection, double/triple-click `InlineCanvasComposer`, `MultiSelectFloatingToolbar`, `ConnectorLayer` + `ConnectorFloatingToolbar`, `PerformanceHUDView`, precomputed `childCounts`.
- `Sources/AuthCore/Views/Canvas/BlockCardView.swift` — conform to `Equatable` (decoupled from `CanvasCamera` & `scale`), fast `CALayer` `shadowPath` background, `⌘+Click` multi-select toggle, group drag when multi-selected, 4-side aesthetic arrow port dots on hover.
- `Sources/AuthCore/Views/Canvas/CardFloatingToolbar.swift` — add `Connect Arrow` (`arrow.up.right`) button.
- `Sources/AuthCore/Views/Page/PromptComposerView.swift` — bind to optional external draft text, add prominent **`Side Chat`** / **`Bottom`** dock switcher button directly inside the composer footer.
- `Sources/AuthCore/Views/RightPane/RightChatPane.swift` — bind `session.composerDraftText` + prominent **`Bottom`** undock button.
- `Sources/AuthCore/Views/Markdown/MarkdownParser.swift` — add `MDBlock.mathBlock(String)` parsing (`$$...$$`, `\[...\]`, `\begin{align*}...`).
- `Sources/AuthCore/Views/Markdown/MarkdownContentView.swift` — read from `MarkdownRenderCache`, render `.mathBlock` via `MathBlockView`.
- `Sources/AuthCore/Views/Markdown/RichInlineRenderer.swift` — move `WorkspaceFileIndex` strictly off main thread, use `MarkdownRenderCache`, upgrade inline math to `STIXTwoMath` + baseline-aligned 2D `MathTypesetter` images for complex expressions.
- `Sources/AuthCore/Views/SettingsView.swift` — add **Performance & Resources** section (live RAM/CPU/FPS readout, Idle Agent Sleep selector, Sleep Idle Agents button, Show Performance HUD toggle).
- `Sources/AuthCore/Views/Components/CommandPaletteView.swift` — register new commands (`Merge Selected Cards`, `Toggle Performance HUD`, `Sleep Idle Agents`, `Undo`, `Redo`, `Select All Cards`).
- `Sources/AuthCore/SelfTest/SelfTestRunner.swift` — register `SelfTestPhaseV3.swift`.

### New Files
- `Sources/AuthCore/State/CanvasUndoManager.swift` — per-canvas value-snapshot Undo/Redo stack (`maxDepth = 50`).
- `Sources/AuthCore/State/ResourceMonitor.swift` — zero-overhead-when-hidden Mach RAM/CPU/FPS + ACP process sampler & `PerformanceHUDView`.
- `Sources/AuthCore/Views/Canvas/CanvasDisplaySync.swift` — ProMotion 120Hz `CADisplayLink` gesture coalescer + GPU-tiled `DotGridLayer` + `CardShadowView`.
- `Sources/AuthCore/Views/Canvas/InlineCanvasComposer.swift` — double/triple-click in-place canvas card composer at exact `(worldX, worldY)`.
- `Sources/AuthCore/Views/Canvas/MultiSelectFloatingToolbar.swift` — floating multi-card toolbar (AI Merge, Quick Combine, Ask About Selection, Batch Color, Align/Distribute, Copy, Fork, Delete).
- `Sources/AuthCore/Views/Canvas/ConnectorLayer.swift` — aesthetic arrow geometry (`ConnectorGeometry`), live draft arrow, hit-testing, and `ConnectorFloatingToolbar`.
- `Sources/AuthCore/Views/Markdown/MarkdownRenderCache.swift` — bounded `NSCache` for parsed Markdown, inline runs, syntax highlighting, and typeset math.
- `Sources/AuthCore/Views/Markdown/Math/MathAST.swift` — TeX math AST nodes & font style enums.
- `Sources/AuthCore/Views/Markdown/Math/MathParser.swift` — recursive-descent LaTeX math parser (fractions, radicals, scripts, limits, stretchy delimiters, matrices, cases, aligned, accents, symbols).
- `Sources/AuthCore/Views/Markdown/Math/MathTypesetter.swift` — CoreText/CoreGraphics 2D TeX box-model layout & Retina renderer using macOS `STIXTwoMath.otf`.
- `Sources/AuthCore/Views/Markdown/Math/MathBlockView.swift` — centered display math block view with hover `Copy LaTeX` button.
- `Sources/AuthCore/SelfTest/SelfTestPhaseV3.swift` — comprehensive automated verification tests for every V3 feature.

---

## 12. Phased Implementation Roadmap & Verification Gates

Implement strictly phase-by-phase. **Every phase must build cleanly with `./build.sh` and pass `/Applications/Auth.app/Contents/MacOS/Auth --self-test all` before proceeding.**

### Phase 1 — ProMotion 120Hz Engine, Resource Efficiency & Unlimited Card Sizing (Items 2, 4, 5)
1. Remove `maxCardWidth` & `maxCardHeight` caps in `TreeLayoutEngine` (keep `minCardWidth = 160`, `minCardHeight = 96`), widen `ViewportState` scale to `0.10...3.00`.
2. Build `MarkdownRenderCache.swift` and wire it into `MarkdownContentView`, `RichInlineRenderer`, and `CodeBlockView`; move `WorkspaceFileIndex` strictly off the main thread.
3. Refactor `InfiniteCanvasView` + `BlockCardView` to single GPU world transform + `.equatable()` cards decoupled from `CanvasCamera` & `scale`; replace `DotGrid` CPU loop with GPU-tiled `DotGridLayer`; replace dynamic SwiftUI `.shadow` with `CALayer.shadowPath`; add `CADisplayLink` VSync coalescing and remove `.mouseMoved` monitor.
4. Add cached `AgentCatalog` persistence, lazy ACP spawn, optional Idle Agent Auto-Sleep, window occlusion pause, and `ResourceMonitor` + `PerformanceHUDView` (`⌘⇧I`) + Settings → Performance tab.
- **Gate 1:** `./build.sh` + `--self-test all` (add tests for unlimited `resized2D` e.g. `2500×3200`, `MarkdownRenderCache` hit/eviction, non-blocking `WorkspaceFileIndex`). Manually verify via `⌘⇧I` Performance HUD: locked **120 FPS** during continuous pinch-zoom and pan with 10+ long cards, idle RAM < 110 MB before spawning agents, idle CPU < 0.3%.

### Phase 2 — Keyboard Delete & Full Multi-Step Undo / Redo (`⌃Z` & `⌘Z`) (Item 6)
1. Build `CanvasUndoManager.swift` and attach per-canvas undo stacks to `WorkspaceController`.
2. Instrument delete, move, resize, reset size, color change, tidy, and card creation with undo checkpoints.
3. Wire `Delete`/`Backspace` key on canvas (cleanly deleting selected card(s) with non-destructive child re-parenting + toast) and **both `⌃Z` and `⌘Z`** for Undo (`⌃⇧Z` / `⌃Y` / `⌘⇧Z` for Redo), preserving native `NSTextView` undo and terminal `⌃Z` SIGTSTP.
- **Gate 2:** `./build.sh` + `SelfTestPhaseV3` tests proving multi-step Undo/Redo across delete, move, resize, color change, and tidy, plus verifying deleted children re-parenting & full restoration on undo.

### Phase 3 — Marquee Multi-Select, `⌘+Click`, AI Card Merge & Double-Click Inline Creation (Items 1a, 1b, 1c)
1. Upgrade `WindowSession` to `selectedBlockIds: Set<UUID>` + `primarySelectedBlockId`, wire `⌘+Click`/`⇧+Click` toggle, `⌘A` select all, and group multi-drag.
2. Convert one-finger drag on empty canvas to live **Marquee Box Selection** (Space+drag / middle-mouse for mouse hand-pan).
3. Build `MultiSelectFloatingToolbar.swift` with **AI Merge & Synthesize** (Keep/Replace originals), **Quick Combine**, **Ask AI About Selection**, **Batch Color**, **Align & Distribute**, **Copy Markdown**, **Fork Selection**, and **Batch Delete** (all undoable!).
4. Build `InlineCanvasComposer.swift` triggered by double/triple-click anywhere on empty canvas to type and spawn a card at that exact `(worldX, worldY)` position.
- **Gate 3:** `./build.sh` + `SelfTestPhaseV3` tests for marquee rect intersection math, `⌘+Click` toggling, group drag delta application, align/distribute geometry, quick combine + undo, and inline exact-coordinate block creation.

### Phase 4 — Purely Visual Aesthetic Arrows (`CanvasConnector`) (Item 7)
1. Add `CanvasConnector` to `CanvasDocument` with tolerant JSON decoding and automatic cleanup on block deletion (preserved by Undo/Redo).
2. Build `ConnectorLayer.swift`: 4-edge card hover ports, drag-to-connect live curved arrow with magnetic target snapping, `.auto` nearest-face anchor math, crisp arrowheads, Bézier hit-testing, and `ConnectorFloatingToolbar` (color, dashed/solid, flip, label, delete).
3. Add `Connect` button on `CardFloatingToolbar`.
- **Gate 4:** `./build.sh` + `SelfTestPhaseV3` tests proving: `CanvasConnector` tolerant decode, auto-anchor selection, hit-test accuracy, delete + undo restoration, and **zero appearance of connectors in `CanvasContextBuilder` or `TreeLayoutEngine`**.

### Phase 5 — Publication-Grade Native 2D TeX Math Engine (Item 3)
1. Add `MDBlock.mathBlock(String)` to `MarkdownParser.swift` (`$$...$$`, `\[...\]`, `\begin{aligned}`).
2. Build `MathAST.swift`, `MathParser.swift`, `MathTypesetter.swift` (using macOS `STIXTwoMath.otf` + `STIXTwoText.ttf`), and `MathBlockView.swift`.
3. Upgrade `RichInlineRenderer.swift` to use `STIXTwoMath` + baseline-aligned 2D typeset math images for inline fractions/radicals/sums/integrals.
- **Gate 5:** `./build.sh` + `SelfTestPhaseV3` tests for parsing & typesetting nested `\frac`, `\sqrt[3]{x^2+1}`, `\int_a^b f(x)\,dx`, `\sum_{i=1}^{n}`, `\begin{pmatrix} a & b \\ c & d \end{pmatrix}`, `\begin{cases}...\end{cases}`, `\begin{aligned}...\end{aligned}`, malformed/streaming LaTeX safety (zero crashes/infinite loops!), and non-zero finite bounding boxes. Visually verify Calculus/Linear Algebra cards match KaTeX quality!

### Phase 6 — Direct Bottom-Bar → Right-Sidebar Chat Switcher & Full End-to-End Verification (Item 8)
1. Add shared `session.composerDraftText` and prominent **`Side Chat`** pill button inside `PromptComposerView` (for both `CanvasBottomComposer` and `EmptyCanvasComposer`) + reciprocal **`Bottom`** button inside `RightChatPane`.
2. Update `CommandPaletteView` & menus for all V3 actions.
3. Run full verification:
   - `./build.sh` (0 errors)
   - `/Applications/Auth.app/Contents/MacOS/Auth --self-test all` (all legacy + V2 + V3 suites green)
   - `codesign --verify --deep --strict /Applications/Auth.app`
   - Live ProMotion 120Hz verification with `⌘⇧I` HUD + live Antigravity & Claude merge/inline-spawn test.

---

## 13. Pitfalls & Non-Negotiable Constraints

1. **NEVER pass `CanvasCamera` (`@ObservedObject`) or live `scale` into `BlockCardView`:** Doing so defeats the entire 120Hz ProMotion architecture by forcing SwiftUI to re-evaluate every card's body on every frame. Transform ONCE at the world layer!
2. **NEVER use `WKWebView` for math rendering:** A single `WKWebView` spawns separate `WebContent` / `Networking` / `GPU` helper processes consuming 150–300 MB RAM and glitches during 120Hz pinch-zoom. Use pure native CoreText/CoreGraphics with macOS's preinstalled `STIXTwoMath.otf`.
3. **Never hijack `⌃Z` when Terminal has focus, nor `⌘Z`/`Delete` when an `NSTextView` is editing:** Always gate canvas keyboard shortcuts with `!editingText && !terminalFocused && !composing`.
4. **Never let Marquee drag fight card dragging or resize handles:** Only initiate marquee selection when `mouseDown` lands on empty canvas background (never inside a card rect, resize handle, connector port, or floating toolbar).
5. **Keep `CanvasConnector` 100% visual-only:** Never read `doc.connectors` inside `CanvasContextBuilder`, `SessionRouter`, or `TreeLayoutEngine`.
6. **Guard every `MathParser` recursion & loop:** LLM responses frequently emit partial or broken LaTeX while streaming (`\frac{1}{`, unclosed `\begin{pmatrix}`). Enforce strict recursion depth (`maxDepth = 24`) and token loop bounds so malformed LaTeX always falls back gracefully without hanging or crashing.
7. **Zero third-party dependencies & CLT-only build:** Stick strictly to Apple system frameworks (`SwiftUI`, `AppKit`, `CoreText`, `CoreGraphics`, `QuartzCore`, `Foundation`, `Darwin`).
