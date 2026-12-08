# Auth V2 Upgrade & Bug-Fix Master Specification (`V2_UPGRADE_PLAN.md`)

> **Self-Contained Handoff Document.** Attach this file in a brand-new chat and an engineer / AI agent can implement every bug fix, UI redesign, and backend architecture upgrade in **Auth** from zero prior conversation context.
>
> **Do not touch `/Users/bryantneil/Programming/versace/`.** Auth is a completely independent native macOS SwiftUI app at `/Users/bryantneil/Programming/Auth/`, installed to `/Applications/Auth.app`.

---

## Table of Contents

1. [Project Context, Toolchain & Current Baseline](#1-project-context-toolchain--current-baseline)
2. [Critical Bug Fixes (Exact Root Causes & Solutions)](#2-critical-bug-fixes-exact-root-causes--solutions)
   - [2.1 Long-Text Card Overflow & Zoom-In Disappearing Glitch (Bugs 2c & 2h)](#21-long-text-card-overflow--zoom-in-disappearing-glitch-bugs-2c--2h)
   - [2.2 Top Bar Click-Through / Card Hit-Test Bleed (Bug 2f)](#22-top-bar-click-through--card-hit-test-bleed-bug-2f)
   - [2.3 Agent & Model Switcher Popover Closing Prematurely (Bug 2b)](#23-agent--model-switcher-popover-closing-prematurely-bug-2b)
3. [Visual Card Design Overhaul (Features 1a & 1b)](#3-visual-card-design-overhaul-features-1a--1b)
   - [3.1 Free 2D Card Resizing — Width, Height & Corners (1a)](#31-free-2d-card-resizing--width-height--corners-1a)
   - [3.2 Visual-First Card Styling — Floating Swatch Bar & No Text Wall (1b)](#32-visual-first-card-styling--floating-swatch-bar--no-text-wall-1b)
4. [Full-Canvas AI Context & Strict Canvas Isolation Engine (Feature 2a)](#4-full-canvas-ai-context--strict-canvas-isolation-engine-feature-2a)
5. [Decluttered Top Bar, Antigravity `⋮` Menu & Right Auxiliary Hub (Features 2g, 2e, 2d)](#5-decluttered-top-bar-antigravity--menu--right-auxiliary-hub-features-2g-2e-2d)
   - [5.1 Decluttered Top Bar (2g)](#51-decluttered-top-bar-2g)
   - [5.2 Antigravity-Style `⋮` Three-Dots Menu (2g)](#52-antigravity-style--three-dots-menu-2g)
   - [5.3 Right Auxiliary Hub (`sidebar.right`) — Unified Antigravity-Style Tool Pane (2g)](#53-right-auxiliary-hub-sidebarright--unified-antigravity-style-tool-pane-2g)
   - [5.4 Dockable Chat Sidebar Mode (2e)](#54-dockable-chat-sidebar-mode-2e)
   - [5.5 Optional Kaggle-Inspired Data Panel (2g)](#55-optional-kaggle-inspired-data-panel-2g)
   - [5.6 Multi-Canvas Access: Split Right Sidebar & Multi-Window Architecture (2d)](#56-multi-canvas-access-split-right-sidebar--multi-window-architecture-2d)
6. [Deep-Dive Polish & High-Value Complementary Features](#6-deep-dive-polish--high-value-complementary-features)
7. [Data Model & Persistence Schema Updates](#7-data-model--persistence-schema-updates)
8. [File Map (Modified & New Files)](#8-file-map-modified--new-files)
9. [Phased Implementation Roadmap & Verification Gates](#9-phased-implementation-roadmap--verification-gates)
10. [Pitfalls & Non-Negotiable Constraints](#10-pitfalls--non-negotiable-constraints)

---

## 1. Project Context, Toolchain & Current Baseline

### What Auth Is
**Auth** is a native macOS 14+ SwiftUI + AppKit 2D outward-branching AI canvas app. Users prompt **Antigravity** (`agy acp`) and **Claude** (`claude-agent-acp`) over the local Agent Client Protocol (ACP) — zero extra API billing, reusing the user's existing local CLI logins. Each prompt/response lives in a spatial 2D card that branches outward into trees, with smooth morphing into a full-screen **Page Mode**, a bottom prompt composer, a right-sidebar PTY terminal, and a rich Markdown renderer.

### Environment & Build Constraints (Non-Negotiable)
| Item | Exact Value / Constraint |
|---|---|
| Repo root | `/Users/bryantneil/Programming/Auth/` |
| Installed app | `/Applications/Auth.app` (installed by `./build.sh`, writable without `sudo`) |
| Persistence root | `~/Library/Application Support/Auth/` (`index.json`, `preferences.json`, `Canvases/<id>.json`, `Scratch/<id>/`) |
| Compiler / Toolchain | Swift `6.0.3`, **Xcode Command Line Tools ONLY** (`/Library/Developer/CommandLineTools`, **NO `xcodebuild`**, NO full Xcode IDE) |
| Package format | Pure SwiftPM (`swift-tools-version: 5.9`, macOS 14+), **zero third-party Swift package dependencies** |
| ACP binaries | `/Users/bryantneil/.local/bin/agy` (`agy acp`), `/opt/homebrew/bin/claude-agent-acp`, `/opt/homebrew/bin/node` |
| Finder `$PATH` rule | Finder launches strip `$PATH`. Always use `BinaryResolver.agentEnvironment()` for every child process. |
| Build command | `cd /Users/bryantneil/Programming/Auth && ./build.sh` (Note: inside sandboxed agent shells, `swift build` requires unsandboxed execution to avoid `sandbox-exec: Operation not permitted`.) |
| Test command | `/Applications/Auth.app/Contents/MacOS/Auth --self-test all` (currently 132+ assertions passing) and `codesign --verify --deep --strict /Applications/Auth.app` |

### Existing Source Tree (`Sources/AuthCore/`)
- **App:** `AppDelegate.swift`, `AppIcon.swift`, `Theme.swift`
- **Models:** `CanvasModels.swift`, `ACPModels.swift`
- **Persistence:** `CanvasStore.swift`
- **ACP:** `ACPClient.swift`, `ACPTransport.swift`, `AgentManager.swift`, `BinaryResolver.swift`, `BranchContextBuilder.swift`
- **Layout:** `TreeLayoutEngine.swift`
- **State:** `CanvasCamera.swift`, `WorkspaceController.swift`, `WorkspaceController+Agents.swift`, `WorkspaceController+Navigation.swift`, `WorkspaceController+Permissions.swift`, `WorkspaceController+Streaming.swift`, `WorkspaceController+Terminal.swift`
- **Views:**
  - `MainShellView.swift`, `SidebarView.swift`, `TopBarView.swift`, `SettingsView.swift`, `BrandIcons.swift`
  - `Canvas/`: `InfiniteCanvasView.swift`, `BlockCardView.swift`, `CanvasGestureHost.swift`
  - `Page/`: `BlockPageView.swift`, `PageGestureHost.swift`, `PermissionBannerView.swift`, `PromptComposerView.swift`, `ToolCallCardView.swift`
  - `Components/`: `AuthPopoverContainer.swift`, `CardColorPopover.swift`, `CommandPaletteView.swift`, `ModelPickerPopover.swift`
  - `Markdown/`: `MarkdownContentView.swift`, `MarkdownParser.swift`, `RichInlineRenderer.swift`, `SyntaxHighlighter.swift`
  - `Terminal/`: `LocalPTYSession.swift`, `RightTerminalPane.swift`
- **SelfTest:** `SelfTestRunner.swift`, `SelfTestPhase2.swift`, `SelfTestPhase3.swift`, `SelfTestPhase5.swift`, `SelfTestPhaseD.swift`, `SelfTestLive.swift`

---

## 2. Critical Bug Fixes (Exact Root Causes & Solutions)

Every bug below was traced directly to its exact lines in the current Auth codebase.

### 2.1 Long-Text Card Overflow & Zoom-In Disappearing Glitch (Bugs 2c & 2h)

#### Observed Symptoms
1. **(2c) Overflow:** When an AI response is long (e.g., multi-section math/code explanations with ASCII diagrams and tables taller than the app window), the rounded card background and border stop mid-response at a fixed height (~window height), while the remaining Markdown text and tables spill nakedly out of the bottom of the card onto the dot grid.
2. **(2h) Disappearing on Zoom-In:** Zooming in on the spilled lower text causes the entire card to suddenly vanish!

#### Verified Root Cause
1. In `Sources/AuthCore/Views/Canvas/InfiniteCanvasView.swift` (lines 21–51), `BlockCardView` is placed inside a `ZStack(alignment: .topLeading)` whose frame is constrained to `.frame(width: geo.size.width, height: geo.size.height)`.
2. In `Sources/AuthCore/Views/Canvas/BlockCardView.swift` (lines 62–63), the card applies:
   ```swift
   .frame(width: cardWidth)
   .frame(minHeight: TreeLayoutEngine.cardHeight, alignment: .topLeading)
   ```
   **WITHOUT `.fixedSize(horizontal: false, vertical: true)`!**
3. Because SwiftUI proposes `geo.size.height` (e.g., `780pt`) to `BlockCardView`, `VStack` clamps its own reported height, `cardSurface` background, border stroke, and `GeometryReader` measurer to `~780pt`, even though inner `MarkdownContentView` elements (which *do* use `.fixedSize(horizontal: false, vertical: true)`) expand to `~1500pt` and overflow outside the card!
4. `BlockCardView`'s `GeometryReader` then reports the *clamped* height (`780pt`) to `camera.cardHeights[block.id]`.
5. When the user zooms into the lower spilled text (`y = 900..1500`), `InfiniteCanvasView.visibleBlocks(in:)` (lines 79–85) computes `TreeLayoutEngine.rect($0, heights: camera.cardHeights)` using the stale/clamped `780pt` height, concludes the card does not intersect the visible world rect, and **culls the entire card out of the SwiftUI tree**!

#### Exact Fix
1. **Unconstrained vertical layout in Auto-Height mode (`block.customHeight == nil`):**
   - In `BlockCardView.swift`, when `block.customHeight == nil`, apply `.fixedSize(horizontal: false, vertical: true)` on the card body container **before** `.background(cardSurface)`, `.overlay(border)`, and the height-measuring `GeometryReader`.
   - Also place the world-space `ForEach(visible)` inside a `ZStack(alignment: .topLeading)` with `.frame(width: 0, height: 0, alignment: .topLeading)` (positioned at `(0, 0)`) OR `.fixedSize()` on each card wrapper so the parent viewport `geo.size.height` NEVER proposes a vertical cap to any auto-height card!
   - Result: A `2200pt`-tall response card renders a continuous `2200pt` rounded card surface and border all the way to the bottom, and `camera.cardHeights[block.id]` receives the exact true `2200pt` height.
2. **Clipped scrollable container in Custom-Height mode (`block.customHeight != nil` — see Section 3.1):**
   - When the user explicitly drags a card's vertical/corner resize handle, set `.frame(width: cardWidth, height: customHeight, alignment: .topLeading)`, wrap the Markdown response + thinking + tool chips inside an internal `ScrollView(.vertical, showsIndicators: true)`, and apply `.clipShape(RoundedRectangle(cornerRadius: Theme.cardCornerRadius, style: .continuous))` so content NEVER overflows outside the card bounds.
3. **Bulletproof Viewport Culling (`InfiniteCanvasView.visibleBlocks(in:)`):**
   - Increase the world-space culling padding from `260` to `max(600, 400 / max(viewport.scale, 0.25))` (in world coordinates, or keep generous margin).
   - **Never cull** the currently `selectedBlockId`, any block with `status.isActive`, or any block currently being dragged/resized.
   - Update `TreeLayoutEngine.height(for:heights:)` to return `block.customHeight` (clamped) when set, otherwise `max(cardHeight, heights[block.id] ?? cardHeight)`.
   - Clear stale height measurements (`camera.cardHeights[id]`) when a card's width changes or when toggling customHeight back to `nil` so it re-measures cleanly.

---

### 2.2 Top Bar Click-Through / Card Hit-Test Bleed (Bug 2f)

#### Observed Symptom
When a card on the canvas is panned upward so part of it lies behind `TopBarView`, clicking icons in the Top Bar (e.g., Terminal, Folder, Tidy) clicks the hidden card underneath instead of the Top Bar button.

#### Verified Root Cause
1. In `Sources/AuthCore/Views/MainShellView.swift` (lines 47–59), `TopBarView` is declared *before* `ZoomContainerView` inside a `VStack(spacing: 0)`.
2. `InfiniteCanvasView` (line 51) applies `.clipped()`. **In SwiftUI on macOS, `.clipped()` only clips visual rendering (`masksToBounds`) — it does NOT clip hit-testing!**
3. Because `ZoomContainerView` is a later sibling in `VStack`, AppKit/SwiftUI hit-testing checks `ZoomContainerView` (and its unclipped `BlockCardView` children positioned at negative `y`) *before* `TopBarView`, letting off-screen cards steal toolbar clicks.

#### Exact Fix (Two-Layer Guarantee)
1. **SwiftUI z-ordering & opaque chrome hit surfaces (`MainShellView.swift`):**
   - Give `TopBarView` `.zIndex(30)` and `.contentShape(Rectangle())`.
   - Give `SidebarView` and `RightAuxiliaryPane` `.zIndex(25)` and `.contentShape(Rectangle())`.
   - Give `ZoomContainerView` `.zIndex(0)` and `.clipped()` + `.contentShape(Rectangle())`.
2. **AppKit-level hard hit-test clip (`CanvasHitClipContainer` in `Sources/AuthCore/Views/Canvas/CanvasGestureHost.swift`):**
   - Create a tiny generic `NSViewRepresentable` wrapper (`HitClippedView<Content: View>`) backed by an `NSHostingView` subclass whose `hitTest(_ point: NSPoint) -> NSView?` checks:
     ```swift
     override func hitTest(_ point: NSPoint) -> NSView? {
         let local = convert(point, from: superview)
         guard bounds.contains(local) else { return nil }
         return super.hitTest(point)
     }
     ```
   - Wrap the world-space card layer inside `InfiniteCanvasView` with this `HitClippedView` (or apply it directly on `CanvasGestureHost`'s container view).
   - **Result:** It is physically impossible at the AppKit responder level for any card or resize handle panned above `y = 0`, left of `x = 0`, or past the right edge to steal clicks from `TopBarView`, `SidebarView`, or the Right Auxiliary Pane.

---

### 2.3 Agent & Model Switcher Popover Closing Prematurely (Bug 2b)

#### Observed Symptom
In the bottom chat bar, opening the Agent/Model/Effort picker and clicking to change the agent (or model) immediately closes the popover after a single click, making it frustrating to switch agent, pick a model, and adjust effort (or change your mind) in one fluid interaction.

#### Verified Root Cause
1. In `Sources/AuthCore/Views/Components/ModelPickerPopover.swift` (line 48), `ModelPickerBody` explicitly closes the popover on selection:
   ```swift
   onSelectModel: { onSelectModel($0); open = false }
   ```
2. Worse, when switching provider (`Antigravity` ↔ `Claude`) inside `UnifiedAgentModelPicker`, `PromptComposerView` calls `onAgentChange?(newAgent)` → `controller.setCanvasDefaultAgent(newAgent)` → mutates `documents[activeCanvasId]` → re-renders `InfiniteCanvasView` and `CanvasBottomComposer`. Because the trigger pill's text width changes (e.g., `"Gemini 4 Neon · Med"` → `"Sonnet 5.5 · Med"`) and `AuthPopoverContainer` re-runs `updateNSView`, SwiftUI/AppKit can tear down or dismiss the popover mid-interaction!

#### Exact Fix
1. **Stay Open Across All Selections (`ModelPickerPopover.swift`):**
   - Remove `open = false` from `onSelectModel`, `onSelectAgent`, and `onSelectEffort`.
   - Clicking **Antigravity** / **Claude** switches the provider tab live, updates the active agent, and shows that provider's models + effort controls immediately **without closing the popover**.
   - Clicking a **Model** or **Effort** updates the selection with an instant checkmark highlight **while keeping the popover open** so the user can also adjust effort or switch agents again effortlessly.
   - Dismissal happens ONLY when the user:
     - clicks outside the popover (`.transient` behavior),
     - presses `Esc`,
     - clicks the trigger pill again, or
     - clicks a subtle `Done` / `✕` button in the popover header (optional convenience).
2. **Rock-Solid `NSPopover` Anchor Stability (`AuthPopoverContainer.swift`):**
   - Ensure `AuthPopoverContainer.updateNSView` updates `coordinator.hostingController.rootView` **in place** when `popover.isShown && isPresented` — NEVER closing and re-opening the popover on parent re-renders.
   - Ensure `AuthPopoverContainer` ignores spurious `popoverWillClose` callbacks triggered by transient anchor-frame layout shifts (only setting `isPresented = false` on true user dismissal, and giving the anchor pill a smooth `.fixedSize()` + stable `.id("composer-agent-picker")` so SwiftUI never destroys and recreates the `NSViewRepresentable` when `documents[activeCanvasId]` mutates!).
   - Keep `PromptComposerView`'s `@State` model/effort bindings synced cleanly whenever `agent` changes without recreating the popover host.

---

## 3. Visual Card Design Overhaul (Features 1a & 1b)

### 3.1 Free 2D Card Resizing — Width, Height & Corners (1a)

#### Current Limitation
`BlockNode` only stores `customWidth: Double?`, `BlockCardView` only provides `.leading` and `.trailing` resize handles, and card height is completely locked.

#### Full V2 Specification
1. **Model (`CanvasModels.swift`):**
   - Add `var customHeight: Double? = nil` to `BlockNode` (tolerant decoding: non-finite values decode to `nil`).
   - Constants in `TreeLayoutEngine.swift`:
     ```swift
     static let minCardWidth: CGFloat = 260
     static let maxCardWidth: CGFloat = 1100
     static let minCardHeight: CGFloat = 140
     static let maxCardHeight: CGFloat = 1400
     ```
2. **Layout & Resize Math (`TreeLayoutEngine.swift`):**
   - Update `height(for block: BlockNode, heights: [UUID: CGFloat]) -> CGFloat`:
     - If `let h = block.customHeight, h.isFinite`: return `clamp(CGFloat(h), minCardHeight, maxCardHeight)`.
     - Else: return `max(cardHeight, heights[block.id] ?? cardHeight)`.
   - Add general 2D resize helper:
     ```swift
     struct ResizeEdge: OptionSet {
         let rawValue: Int
         static let left   = ResizeEdge(rawValue: 1 << 0)
         static let right  = ResizeEdge(rawValue: 1 << 1)
         static let top    = ResizeEdge(rawValue: 1 << 2)
         static let bottom = ResizeEdge(rawValue: 1 << 3)
         static let topLeft: ResizeEdge = [.top, .left]
         static let topRight: ResizeEdge = [.top, .right]
         static let bottomLeft: ResizeEdge = [.bottom, .left]
         static let bottomRight: ResizeEdge = [.bottom, .right]
     }

     static func resized2D(
         origin: CanvasPoint,
         originSize: CGSize,
         delta: CGSize,
         scale: Double,
         edges: ResizeEdge
     ) -> (size: CGSize, origin: CanvasPoint)
     ```
     - Dragging `.left` anchors the right edge (`origin.x` shifts by `originSize.width - newWidth`).
     - Dragging `.top` anchors the bottom edge (`origin.y` shifts by `originSize.height - newHeight`).
     - Dragging any corner (`.bottomRight`, `.bottomLeft`, `.topRight`, `.topLeft`) resizes **both** width and height smoothly in a single gesture!
3. **Interactive Handles & Cursors (`BlockCardView.swift`):**
   - Place invisible `10pt`-wide hit strips along all 4 edges (`.leading`, `.trailing`, `.top`, `.bottom`) plus `16×16pt` corner hit zones at all 4 corners (corners take gesture priority over edges).
   - Visual affordances on hover/active drag:
     - Active edge shows a clean `2pt` accent bar along that border.
     - Bottom-right corner shows a subtle diagonal grip glyph (`3` tiny dots or corner arc) when the card is hovered or selected so free-form 2D resizing is immediately discoverable.
   - Cursors:
     - Left / Right → `NSCursor.resizeLeftRight`
     - Top / Bottom → `NSCursor.resizeUpDown`
     - Corners → custom crisp diagonal resize `NSCursor` (cached `NSImage` drawing `⤢` / `⤡`, zero private APIs, crisp on Retina).
   - **Live Content Reflow & Scroll:**
     - As width changes, Markdown wraps and code blocks reflow live.
     - As height is explicitly dragged (`customHeight != nil`), the card switches cleanly into fixed-height mode: header + prompt stay pinned at the top (or scroll with body if very tall), response Markdown scrolls smoothly inside a `ScrollView(.vertical)`, and a subtle bottom gradient fade appears when more content exists below the fold.
     - Note on trackpad scrolling inside a custom-height card: when hovering over a custom-height card that has scrollable overflow, vertical scroll scrolls the card body (or `⌥`-scroll / wheel at boundary pans the canvas); when the card is at auto-height (`customHeight == nil`), all scroll events pass straight to the canvas pan/zoom!
   - **Double-Click Reset:**
     - Double-clicking Left/Right edge resets `customWidth = nil` (default `360pt`).
     - Double-clicking Top/Bottom edge resets `customHeight = nil` (auto-fit full content height).
     - Double-clicking a Corner resets **both** `customWidth = nil` and `customHeight = nil`.
4. **Controller (`WorkspaceController+Navigation.swift`):**
   - Replace/extend `resizeBlock(_ id:width:positionX:)` with:
     `resizeBlock(_ id: UUID, width: Double?, height: Double?, position: CanvasPoint?, updateWidth: Bool, updateHeight: Bool)`
   - Add `resetBlockSize(_ id: UUID, resetWidth: Bool = true, resetHeight: Bool = true)`.

---

### 3.2 Visual-First Card Styling — Floating Swatch Bar & No Text Wall (1b)

#### Problem
The user is strongly visual and explicitly disliked the right-click `Card Color > Indigo / Terracotta / Emerald / Amber / Rose / Violet / Slate` text-only submenu (Screenshot 1).

#### Solution: Zero-Text-Wall Visual Card Styling
1. **Floating Visual Pill Toolbar Above Selected Card (`CardFloatingToolbar.swift`):**
   - Whenever a single card is selected on the canvas (and not actively dragging/resizing), float a sleek glassmorphic pill (`height: 32pt`, `cornerRadius: 16pt`, subtle 1px border + soft shadow) centered `10pt` above the card's top edge (rendered in screen-space overlay or inverse-scaled so it remains crisp and readable at any canvas zoom level from `40%` to `180%`!).
   - **Contents (100% visual icons & swatches, ZERO text labels):**
     - **8 Live Color Swatch Circles** (`14pt` diameter each, `5pt` spacing): Default (neutral ring with subtle diagonal/surface fill), Indigo, Terracotta, Emerald, Amber, Rose, Violet, Slate.
       - Active swatch displays a crisp white/dark checkmark or `2pt` halo ring.
       - Hover scales the dot `1.18×` with a native tooltip (`"Indigo"`).
       - **One click immediately tints the card** (no right-click required!).
       - **`⌥`-click** (or clicking the adjacent branch-tint icon) applies the color to the entire branch subtree!
     - Subtle `1pt × 14pt` vertical divider.
     - **Quick Visual Action Icons** (`13pt` SF Symbols, tooltips on hover):
       - `arrow.triangle.branch` — Apply current color to entire branch (only shown when block has children).
       - `arrow.up.left.and.arrow.down.right` — Reset custom card size (only shown when `customWidth != nil || customHeight != nil`).
       - `arrow.up.backward.and.arrow.down.forward` (or `rectangle.expand.vertical`) — Open Full Page (`Return`).
       - `trash` — Delete block (subtle danger hover tint).
2. **Cleaned-Up Right-Click Context Menu (`BlockCardView.swift`):**
   - **REMOVE** the plain-text `Menu("Card Color") { ForEach(CardColor.allCases) ... }` submenu completely!
   - Replace with a single clean item: **`Appearance & Color…`** (icon: `paintpalette`) which opens the visual `CardColorPopover` grid right next to the card!
   - Keep the remaining right-click menu super crisp:
     - `Open Full Page`
     - `Branch Follow-Up…`
     - `Appearance & Color…` (opens visual swatch popover)
     - `Reset Card Size` (only if `customWidth != nil || customHeight != nil`)
     - Divider
     - `Copy Prompt` / `Copy Response` / `Fork Branch to New Canvas`
     - Divider
     - `Delete Block & Descendants`

---

## 4. Full-Canvas AI Context & Strict Canvas Isolation Engine (Feature 2a)

### User Requirement
- **Within one canvas:** Every prompt on a canvas — whether starting a new thread from the bottom chat bar, replying to a card, or prompting from the Right Chat Sidebar — must understand and know the history of **all other cards on that same canvas** (plus any files attached in that canvas's **Data** panel).
- **Across different canvases:** Strict 100% isolation. Canvas B must NEVER see any cards, sessions, or Data files from Canvas A. Making a new canvas = starting a completely fresh project/context.

### Current Gap
In `BranchContextBuilder.swift` and `WorkspaceController+Streaming.swift`:
- `SessionRouter.route` returns `.freshRoot` when `parentId == nil` → sends raw `block.promptText` with **zero** awareness of other cards on the canvas!
- `.branchWithContext` only reads `ancestorChain(parentId:in:)` → ignores sibling branches and other root threads on the same canvas.
- `.reuseParent(sid)` reuses the parent's ACP session without informing it of *other* cards added elsewhere on the canvas since the parent ran!

### V2 Architecture: `CanvasContextBuilder` + Session Delta Tracking

1. **Per-Canvas Context Mode (`CanvasModels.swift`):**
   - Add `enum CanvasContextScope: String, Codable, CaseIterable, Sendable { case fullCanvas, branchOnly }`
   - Add `var contextScope: CanvasContextScope = .fullCanvas` on `CanvasDocument` (**default `.fullCanvas`**). Users can optionally switch a canvas to `.branchOnly` via the `⋮` menu if they ever want isolated sub-branches.
2. **Track Seen Canvas Snapshot per ACP Session (`WorkspaceController.swift`):**
   - Maintain in-memory:
     ```swift
     /// Maps acpSessionId → (canvasId, Set<UUID> of blockIds already known to that session, lastDataSignature: String)
     var sessionKnownState: [String: SessionContextSnapshot] = [:]
     ```
   - Also store `var contextCanvasId: UUID` so a session is **NEVER** reused across canvases (hard assertion: `snapshot.canvasId == canvasId`).
3. **Smart Routing & Prompt Construction (`CanvasContextBuilder.swift` — replaces/extends `BranchContextBuilder.swift`):**
   When `runBlock(canvasId:blockId:)` runs on `doc = documents[canvasId]`:
   - Collect all completed/errored/cancelled blocks on **`doc` ONLY** (`otherBlocks = doc.blocks.filter { $0.id != blockId && !$0.promptText.isEmpty }`), excluding the new block itself.
   - Collect all context-enabled `DataItem` entries from **`doc.dataItems` ONLY** (see Section 5.5).
   - **Case A — Fresh ACP Session** (new root prompt, branched card, switched provider, or cold restart):
     - If `doc.contextScope == .fullCanvas` AND (`!otherBlocks.isEmpty || !activeDataItems.isEmpty`):
       Build a structured, token-budgeted context envelope:
       ```xml
       <canvas_context canvas_title="Kalkulus Univariat — Integrals" total_cards="4">
         <canvas_data>
           - [INPUT] /Users/bryantneil/Data/sales_2026.csv (1.24 GB, CSV, columns: date, region, revenue, units)
         </canvas_data>
         <other_canvas_cards>
           <!-- Chronologically ordered cards on THIS canvas not in direct lineage -->
           <card id="1" agent="Antigravity" created="17:10">
             <user>Explain Riemann sums visually</user>
             <assistant>...(condensed if over budget)...</assistant>
           </card>
         </other_canvas_cards>
         <active_branch_lineage>
           <!-- If replying to a parent card, Root → ... → Parent included with highest detail priority -->
           <turn index="1" agent="Claude">
             <user>...</user>
             <assistant>...</assistant>
           </turn>
         </active_branch_lineage>
       </canvas_context>

       <user_prompt>
       {block.promptText}
       </user_prompt>
       ```
     - Record all included `otherBlocks.map(\.id)` + `dataSignature` into `sessionKnownState[sid]`.
   - **Case B — Reusing Warm Parent Session (`.reuseParent(sid)`):**
     - The session already natively holds the direct parent conversation in its own ACP memory.
     - Compute **delta**:
       - `unseenBlocks = otherBlocks.filter { !snapshot.seenBlockIds.contains($0.id) }` (e.g., user created another card elsewhere on the canvas or switched to another branch and came back).
       - `dataChanged = (currentDataSignature != snapshot.dataSignature)`.
     - If `unseenBlocks.isEmpty && !dataChanged`: send `block.promptText` cleanly with zero extra tokens!
     - If `!unseenBlocks.isEmpty || dataChanged`: prepend a compact `<canvas_update>` block containing ONLY the newly added/updated cards on this canvas and/or updated `<canvas_data>`, then update `sessionKnownState[sid]`.
4. **Token-Budget Management (Prevents Context Overflow on Big Canvases):**
   - Constants in `CanvasContextBuilder`:
     - `maxTotalContextChars = 28_000` (~7,000 tokens — leaves plenty of room for huge prompts & tool outputs).
     - **Priority allocation:**
       1. `<canvas_data>` metadata & previews (up to `4_000` chars).
       2. Direct lineage (`Root → … → Parent`) (up to `12_000` chars, newest turns verbatim).
       3. Other cards on the same canvas (up to `12_000` chars, newest cards prioritized; older cards keep full prompt + first `500` chars / heading summary + touched file paths).
   - **Hard Isolation Guarantee (Unit Tested in SelfTest):**
     - `CanvasContextBuilder` takes ONLY a single `CanvasDocument` (never `[UUID: CanvasDocument]`). It is structurally impossible for Canvas B's blocks or data items to leak into Canvas A.

---

## 5. Decluttered Top Bar, Antigravity `⋮` Menu & Right Auxiliary Hub (Features 2g, 2e, 2d)

### 5.1 Decluttered Top Bar (2g)

#### Removed from `TopBarView.swift`
- **Remove** Theme switcher button (`moon.stars.fill` / `sun.max.fill`) → moved into `⋮` Menu & Settings.
- **Remove** Agent dropdown button (`Antigravity ▾`) → agent selection lives cleanly in the Chat Composer & Right Chat Sidebar.
- **Remove** Zoom `%` readout/button (`100%`) → zoom remains accessible via trackpad pinch, `⌘+` / `⌘-` / `⌘0` / `⌘1`, Command Palette, and a **subtle auto-fading floating zoom pill** (bottom-left of canvas, fades out 1.2s after zooming, clickable to reset to `100%`).
- **Remove** standalone Terminal toggle button (`terminal`) → integrated into the unified Right Auxiliary Hub (`sidebar.right`), while ``⌃` `` / `⌃'` still toggles straight to the Terminal pane!

#### Clean V2 Top Bar Layout (`height: 44pt`)
- **Leading (left of window drag area):**
  - Left Sidebar toggle (`sidebar.left`, `⌘B`)
  - Canvas Title (with small `pin.fill` badge when pinned; double-click to inline rename; shows back arrow + breadcrumb in Page Mode)
  - Workspace Folder pill (`Attach Folder…` or folder name + policy dot when attached)
- **Flexible spacer** (`WindowDragArea()`)
- **Trailing:**
  - Permission alert pill (ONLY visible when `pendingPermissions` is non-empty for this canvas)
  - Subtle **Fit All** (`arrow.up.left.and.arrow.down.right.magnifyingglass` or `viewfinder`) & **Tidy** (`wand.and.stars`) icons — compact, unobtrusive, only shown in Canvas Mode
  - **`⋮` Three-Dots Menu Button (`ellipsis`)** — opens the Antigravity-style custom popover (Section 5.2)
  - **`sidebar.right` Auxiliary Panel Button** — toggles the Right Auxiliary Hub (highlighted with accent tint when open; Section 5.3)

---

### 5.2 Antigravity-Style `⋮` Three-Dots Menu (2g)

Matches the clean dark/light surface, icon rhythm, dividers, and submenu chevrons of Antigravity's `⋮` menu (User Screenshot 3). Rendered using `AuthPopoverContainer` (width `220pt`, `cornerRadius: 12pt`, `padding: 6pt`, zero ugly native NSMenu styling).

#### Menu Structure
```text
┌──────────────────────────────┐
│ ✎  Rename                    │  → inline rename canvas title
│ 📌  Pin  (or Unpin)          │  → pins canvas to top of Left Sidebar
│ 📥  Archive  (or Unarchive)  │  → moves canvas to collapsible Archived drawer
├──────────────────────────────┤
│ ◫+ Split                  ›  │  → drilldown/submenu:
│                              │     • Split Right in Sidebar
│                              │     • Open in New Window
│                              │     • Split Another Canvas… (picker)
├──────────────────────────────┤
│ ❐  Copy                   ›  │  → drilldown/submenu:
│                              │     • Copy Canvas as Markdown
│                              │     • Copy Selected Block
│                              │     • Copy Workspace Path
│ ⑂  Fork                   ›  │  → drilldown/submenu:
│                              │     • Duplicate Canvas
│                              │     • Fork Selected Branch to New Canvas
├──────────────────────────────┤
│ ◐  Theme                  ›  │  → System / Dark / Light (instant preview)
│ ⌘  Context Scope          ›  │  → Full Canvas (Default) / Strict Branch Only
│ ⚙  Settings…            ⌘,   │  → opens Settings window
│ ⌕  Command Palette…    ⌘⇧P   │  → opens Command Palette
└──────────────────────────────┘
```

- Submenus (`Split ›`, `Copy ›`, `Fork ›`, `Theme ›`, `Context Scope ›`) expand cleanly inline or via a sleek animated slide-in sub-page inside the `AuthPopoverContainer` (with a `‹ Back` header, matching modern Antigravity/Raycast popovers without awkward cascading macOS NSMenu glitches).

---

### 5.3 Right Auxiliary Hub (`sidebar.right`) — Unified Antigravity-Style Tool Pane (2g)

Replaces the single-purpose `RightTerminalPane` with a unified, resizable **`RightAuxiliaryPane`** (`width: 320...820pt`, default `420pt`, left-edge drag handle + double-click to reset).

#### Top Header of Right Auxiliary Pane (`height: 44pt`)
- **When on Hub Home:** Compact title / back indicator + Maximize-pane toggle (`arrow.up.left.and.arrow.down.right`, toggles `420pt` ↔ `680pt`) + Close (`xmark`).
- **When inside a Tool (`Chat`, `Terminal`, `Data`, `Split Canvas`):**
  - Left: **Home / Tool Switcher Pill** (`square.grid.2x2` or back chevron `‹` + current tool icon & name — click to return to Hub Home, or click compact icon tabs `[Chat | Terminal | Data | Split]` to switch tools in 1 click without losing state!).
  - Right: Tool-specific quick actions (e.g., for Terminal: `cd`, Clear, Restart, Open in Terminal.app; for Data: Refresh; for Split Canvas: Open in Window, Swap with Main) + Close (`xmark`).

#### Hub Home View Design (Inspired directly by Antigravity's Right Pane — User Screenshot 4)
Clean, breathable, high-contrast minimal design:
1. **Top Search Input:**
   - Rounded pill search bar (`Search tools, blocks, or data…`) with magnifying glass icon and subtle accent ring on focus, plus a tiny `⋮` button on the right (quick options: `Reset Panel Width`, `Dock Chat Here / Bottom`, `Clear Terminal`).
   - Typing immediately filters the tools, Data files, and Canvas blocks below!
2. **Primary Tool List** (Antigravity's exact spacious icon + label vertical list):
   - `Chat` (`bubble.left.and.bubble.right`) — Open full-height docked Chat Sidebar for this canvas
   - `Terminal` (`terminal`) — Embedded interactive PTY zsh shell (`⌃\``)
   - `Data` (`cylinder.split.1x2`) — Kaggle-style Data Input / Output / Table of Contents workspace
   - `Split Canvas` (`rectangle.split.2x1`) — Open a second canvas side-by-side in this sidebar
   - `Attach File to Data` (`doc.badge.plus`) — Quick file picker that attaches directly to Data & opens Data view
3. **Live Collapsible Resource Sections** (matching Antigravity's `Artifacts (1)`, `Subagents (3)`, `Background Tasks (5)` aesthetic with subtle pill count badges):
   - **`Data`** `(N)` — Lists attached input files/folders; click to jump to Data panel or QuickLook preview.
   - **`Active / Recent Blocks`** `(N)` — Lists the current canvas's blocks (with live streaming dot if running); click to center & select that card on the canvas.
   - **`Outputs`** `(N)` — Lists files created/edited by agents in this canvas's workspace/scratch directory; click to QuickLook or Reveal in Finder.

#### State Preservation Across Tool Switching
- Switching from `Terminal` → `Data` → `Chat` → `Terminal` **NEVER kills the running PTY shell** (`TerminalSessionModel` stays alive in memory and its `NSTextStorage` scrollback is preserved!).
- Likewise, a Split Canvas remembers its camera/scroll position when switching tabs.

---

### 5.4 Dockable Chat Sidebar Mode (2e)

#### User Requirement
Ability to open the Chat Bar as a full-height sidebar (just like the Terminal) so the user can chat linearly in the sidebar instead of only using the floating bottom pill on the canvas.

#### Exact Behavior & Sync
1. **Two Chat Dock Modes (`Preferences.chatDockMode`):**
   - `.bottomPill` (default) — Existing floating bottom pill composer at the bottom of `InfiniteCanvasView`.
   - `.rightSidebar` — Chat lives inside `RightAuxiliaryPane` (`RightPaneTool.chat`), and the bottom floating pill on the canvas automatically hides so the 2D canvas gets maximum breathing room!
2. **One-Click Toggle:**
   - On the bottom floating pill composer (`CanvasBottomComposer`), add a subtle icon button in the composer header/footer: `sidebar.right` (tooltip: `"Dock Chat in Right Sidebar"`).
   - Inside the Right Chat Sidebar header, provide the reciprocal icon button: `dock.arrow.down.rectangle` (tooltip: `"Undock to Bottom Bar"`).
   - Also toggleable via Hub Home (`Chat`), Command Palette (`Toggle Chat Sidebar`), and shortcut (`⌘⇧J`).
3. **Right Chat Sidebar UI (`RightChatPane.swift`):**
   - **Scope Header:** Shows active target:
     - Either **`Canvas Chat (Full Context)`** (when no card is selected or starting a new root turn — prompts still see the full canvas via Section 4!)
     - Or **`Replying to: "<selected card title>"`** with a clear `×` chip to switch back to a new thread on the canvas.
   - **Scrollable Conversation Feed:**
     - Renders the active canvas's blocks in clean vertical chat layout (chronological or active-branch filter pill: `All Canvas` / `Selected Branch`).
     - Each message shows user prompt bubble + agent icon/model badge + rendered `MarkdownContentView` + tool call chips + a subtle **`Locate on Canvas`** (`scope`) button that smoothly pans & highlights that exact card on the 2D canvas!
     - Clicking a card on the 2D canvas smoothly scrolls the Right Chat Sidebar to that message (bidirectional sync!).
   - **Pinned Bottom Composer:**
     - Reuses `PromptComposerView` (with the fixed persistent `UnifiedAgentModelPicker`, model/effort selector, and attached Data pill indicator).
     - Submitting a prompt creates the new `BlockNode` on the 2D canvas, streams simultaneously in both the Right Chat Sidebar AND the 2D canvas card, and gently pans the canvas so the new card stays visible!

---

### 5.5 Optional Kaggle-Inspired Data Panel (2g)

#### User Requirement
Inside the Right Auxiliary Hub, include an optional **`Data`** tool inspired by Kaggle's right sidebar (User Screenshot 5: `Input` with `+ Add Input` & `↑ Upload`, `Output` directory browser, and `Table of contents`), allowing the user to attach **large local datasets / files / folders** ("big data") without cluttering the canvas and without artificial size caps.

#### Architecture & Zero-Cap Large File Handling
1. **Data Model (`CanvasModels.swift`):**
   ```swift
   enum DataStorageKind: String, Codable, Sendable {
       case linkedReference   // Zero-copy pointer to user's existing local path (handles 10GB+ files instantly!)
       case managedCopy       // Copied into ~/Library/Application Support/Auth/Data/<canvasId>/
   }

   struct CanvasDataItem: Codable, Identifiable, Equatable, Sendable {
       var id: UUID = UUID()
       var displayName: String
       var path: String                    // Standardized absolute local path
       var isDirectory: Bool = false
       var byteSize: Int64 = 0
       var storageKind: DataStorageKind = .linkedReference
       var includeInContext: Bool = true   // Inject path + schema/preview into <canvas_data>
       var schemaSummary: String?          // Auto-sniffed lightweight summary (e.g. "CSV · 12 cols: id, date, ...")
       var addedAt: Date = Date()
   }
   ```
   - Add `var dataItems: [CanvasDataItem] = []` to `CanvasDocument` (tolerant decoding defaults to `[]`).
2. **Three Collapsible Kaggle-Style Sections (`RightDataPane.swift`):**
   - **Section 1 — `Input` (collapsible chevron, expanded by default):**
     - Action Row (exact Kaggle twin-pill aesthetic):
       - **`+ Add Input`** (rounded pill button): Opens `NSOpenPanel` allowing **multiple files AND folders** (`canChooseFiles = true`, `canChooseDirectories = true`, `allowsMultipleSelection = true`). Stores as `.linkedReference` — **zero copying, instant even for 50 GB datasets / folders!**
       - **`↑ Upload`** (rounded pill button): Opens `NSOpenPanel` (or accepts Finder drag-and-drop onto the drop zone) and copies files into `~/Library/Application Support/Auth/Data/<canvasId>/` (`.managedCopy`) for portable self-contained canvas data (warns/suggests `Add Input` link if a single file is > 500 MB so we don't accidentally duplicate huge datasets on disk!).
     - **Attached Items List:**
       - Each row shows: file-type SF Symbol (`tablecells` for CSV/TSV/Parquet, `doc.text` for TXT/MD/JSON, `doc.richtext` for PDF, `photo` for images, `folder.fill` for directories), filename, formatted size (`1.42 GB`), and optional 1-line `schemaSummary` caption.
       - Right-side hover actions:
         - Context toggle (`eye` / `eye.slash` — whether AI receives it in `<canvas_data>`)
         - QuickLook / Open (`doc.viewfinder` — opens with macOS `QLPreviewPanel` or `NSWorkspace.shared.open`)
         - Copy Path (`doc.on.doc`)
         - Reveal in Finder (`folder`)
         - Remove (`trash` — for `.linkedReference` removes only the link, NEVER touches the user's original file; for `.managedCopy` removes only Auth's managed copy).
     - **Lightweight Metadata Sniffer (`DataMetadataSniffer.swift` — runs on background queue, reads ≤ 8 KB!):**
       - Never loads large files into memory! Uses `FileHandle` to read only the first `8192` bytes:
         - `.csv` / `.tsv`: extracts header column names + first 2 sample rows.
         - `.json` / `.jsonl`: extracts top-level keys or first object schema.
         - `.txt` / `.md` / `.py` / `.swift`: extracts first 5 non-empty lines + line count estimate.
         - Directory: counts immediate child files/extensions (non-recursive cap at 50 entries).
         - Binary / `.parquet` / `.sqlite` / `.pdf` / `.xlsx`: records extension + file size + exact path so Antigravity/Claude can inspect it with Python/CLI tools.
   - **Section 2 — `Output` (collapsible chevron):**
     - Header shows active output folder path (`workspacePath` if attached, else `~/Library/Application Support/Auth/Scratch/<canvasId>/`) + refresh icon (`arrow.clockwise`).
     - Lists files created/modified in that folder (sorted newest first, plus highlights files referenced in `block.touchedFiles` across this canvas).
     - Click to QuickLook/Open, right-click to Copy Path / Reveal in Finder / Move to Input.
   - **Section 3 — `Table of contents` (collapsible chevron):**
     - Auto-generated outline built from the active canvas's `blocks` and their Markdown `#` / `##` headings (parsed via existing `MarkdownParser`).
     - Shows empty state illustration + `"No sections yet — start prompting on the canvas"` when empty (matching Kaggle's clean empty state).
     - Clicking any block or heading smoothly pans & centers the 2D canvas on that card (and selects it)!
3. **AI Agent Integration:**
   - Every item with `includeInContext == true` is injected into `<canvas_data>` by `CanvasContextBuilder` (Section 4) with its exact absolute path, size, and sniffed schema summary, along with an explicit note to the agent: *"The user attached these local datasets/files to this canvas. You may inspect, analyze, or script against them directly using their exact paths."*

---

### 5.6 Multi-Canvas Access: Split Right Sidebar & Multi-Window Architecture (2d)

#### User Requirement
Right-clicking another canvas in the Left Sidebar should let the user open it either **in a new window** OR **in the right sidebar (split view)**, just like Antigravity's split chat experience.

#### Part A — Architectural Split: Singleton `WorkspaceController` + Per-Window `WindowSession`
Currently, `WorkspaceController` holds *both* shared data (`documents`, `summaries`, `store`, `agents`, `preferences`) AND single-window view state (`activeCanvasId`, `selectedBlockId`, `pageBlockId`, `camera`, `zoom`). Supporting true multi-window AND split-sidebar canvases requires cleanly separating these two layers:

1. **Create `Sources/AuthCore/State/WindowSession.swift` (`@MainActor final class WindowSession: ObservableObject`):**
   - Owns per-window UI state:
     - `let id = UUID()`
     - `@Published var activeCanvasId: UUID?`
     - `@Published var selectedBlockId: UUID?`
     - `@Published var pageBlockId: UUID?`
     - `let camera = CanvasCamera()`
     - `let zoom = ZoomState()`
     - `@Published var sidebarVisible: Bool`
     - `@Published var rightPaneVisible: Bool`
     - `@Published var rightPaneTool: RightPaneTool` (`.hub`, `.chat`, `.terminal`, `.data`, `.splitCanvas(UUID)`)
     - `@Published var splitCanvasSession: CanvasViewportSession?` (an embedded lightweight canvas session with its own `CanvasCamera`, `selectedBlockId`, and `pageBlockId` for the right-sidebar split canvas!)
     - `@Published var chatDockMode: ChatDockMode` (`.bottomPill` / `.rightSidebar`)
     - `@Published var composerAgent: AgentProvider`
     - `@Published var paletteScope: CommandPaletteScope?`
     - `@Published var focusComposerToken = 0`
   - Holds `unowned let controller: WorkspaceController`.
2. **Shared `WorkspaceController`:**
   - Continues owning `store`, `agents`, `documents`, `summaries`, `preferences`, `pendingPermissions`, `terminal` (or per-window `TerminalSessionModel`), streaming buffers, and persistence.
   - All document mutations (`submitPrompt(in canvasId:...)`, `mutateCanvas(canvasId)`, `mutateBlock(canvasId, blockId)`, `resizeBlock(in canvasId:...)`, `setCardColor(in canvasId:...)`) take an explicit `canvasId` (defaulting to the calling session's `activeCanvasId`) so **edits and live AI streaming immediately reflect in EVERY open window and split sidebar displaying that canvas!**
3. **Multi-Window Management (`AppDelegate.swift`):**
   - Replace `private var window: NSWindow!` with `private var windowEntries: [UUID: (window: NSWindow, session: WindowSession)] = [:]`.
   - Add `@MainActor func openCanvasInNewWindow(_ canvasId: UUID)`:
     - Ensures `controller.ensureLoaded(canvasId)`.
     - Creates a new `WindowSession(controller: controller, initialCanvasId: canvasId)`.
     - Spawns a new `NSWindow` offset by `(+28, -28)` from the key window (or centered if none), hosting `MainShellView().environmentObject(controller).environmentObject(session).environmentObject(controller.agents)`.
     - Registers `windowWillClose` to clean up `windowEntries[session.id]` and commit that window's camera viewport.
   - Update `installKeyMonitor()` and menu actions (`newCanvas`, `toggleSidebar`, `fitAll`, `zoomIn`, `zoomOut`, etc.) to target the **currently key window's `WindowSession`** (`activeWindowSession`) instead of a single hardcoded window!
   - Update `refreshWindowAppearance()` to update `backgroundColor` across ALL open windows.

#### Part B — Right-Sidebar Split Canvas (`RightSplitCanvasPane.swift`)
- When the user right-clicks Canvas B in the Left Sidebar and chooses **`Open in Right Sidebar`** (or picks `Split > Split Right in Sidebar` from `⋮`):
  - `controller.ensureLoaded(canvasBId)`
  - Sets `session.rightPaneTool = .splitCanvas(canvasBId)` and `session.rightPaneVisible = true` (widening the right pane smoothly to at least `480pt` if it was narrower).
  - Renders a compact Split Canvas Header (`Canvas B Title`, `Swap with Main` button `arrow.left.arrow.right`, `Open in New Window` button `macwindow.badge.plus`, `Fit All`, `Close`) above a live, interactive **`InfiniteCanvasView`** bound to `session.splitCanvasSession`!
  - Users can pan, zoom, select cards, copy responses, and even prompt directly inside the split canvas while keeping Canvas A open on the left!

#### Part C — Updated Left Sidebar Context Menu (`SidebarView.swift`)
Right-clicking any canvas row in `SidebarView` shows:
- `Open in Right Sidebar` (`rectangle.split.2x1`)
- `Open in New Window` (`macwindow.badge.plus`)
- Divider
- `Rename` (`pencil`)
- `Pin` / `Unpin` (`pin`)
- `Duplicate` (`plus.square.on.square`)
- `Archive` / `Unarchive` (`archivebox`)
- `Reveal Workspace in Finder` (`folder`)
- Divider
- `Delete…` (`trash`, destructive)

---

## 6. Deep-Dive Polish & High-Value Complementary Features

Added based on codebase audit and the user's real workflow (visual learner, Calculus/CS coursework, large datasets, Antigravity + Claude):

1. **Pin & Archive Sections in Left Sidebar (`SidebarView.swift`):**
   - `CanvasDocument` + `CanvasSummary` gain `isPinned: Bool = false` and `isArchived: Bool = false`.
   - Left Sidebar groups canvases cleanly:
     - `PINNED` (only shown when ≥ 1 pinned canvas exists)
     - `CANVASES` (active unarchived canvases, newest first)
     - `ARCHIVED (N)` (collapsed disclosure group at the bottom — keeps sidebar tidy without deleting work).
2. **Drag-and-Drop Files Anywhere onto Canvas / Composer:**
   - Dragging any file or folder from Finder onto the 2D canvas or chat composer automatically adds it to that canvas's **Data** panel (as a `.linkedReference` with sniffed metadata) and shows a crisp toast: `"Added sales_2026.csv to Canvas Data"`.
3. **Transient Auto-Fading Zoom Pill (Canvas Bottom-Left):**
   - Since Zoom `%` is removed from the Top Bar (2g), display a tiny translucent pill (`61% · Reset`) at the bottom-left of the canvas ONLY while zooming and for `1.2s` afterward, then fade out cleanly. Clicking it resets to `100%`.
4. **Canvas Markdown Export & Branch Forking (Powers `⋮` Menu `Copy >` & `Fork >`):**
   - `CanvasExporter.markdown(for doc: CanvasDocument) -> String` exports all trees cleanly as indented Markdown headings + Q&A sections for clipboard copy.
   - `WorkspaceController.forkSubtreeToNewCanvas(from sourceCanvasId: UUID, rootBlockId: UUID)` clones a selected branch into its own standalone canvas.
5. **Lightweight Inline Math Prettifier (Spotted in User Screenshots 1 & 2!):**
   - In the user's screenshots, AI answers contain `$O(\log n)$`, `$\int_a^b f(x)\,dx$`, `$\Delta x$` displayed as raw LaTeX text.
   - Add an optional, zero-dependency, pure-Swift math prettifier in `RichInlineRenderer.swift` that renders inline `$...$` expressions in a subtle serif/italic pill with common LaTeX symbols cleanly converted to Unicode (`\int` → `∫`, `\sum` → `∑`, `\Delta` → `Δ`, `\alpha..\omega` → `α..ω`, `\le/\ge/\ne/\approx/\infty/\to` → `≤/≥/≠/≈/∞/→`, `\cdot/\times` → `·/×`, `\log/\sin/\cos` → `log/sin/cos`, superscripts `^2` → `²`) while keeping copyable raw Markdown intact!
6. **Updated Keyboard Shortcuts (`AppDelegate.swift` + `CommandPaletteView.swift`):**
   - Keep all existing shortcuts (`⌘B` Left Sidebar, `⌃\`` / `⌃'` Terminal, `⌘⇧P` Command Palette, `⌘F` Search Blocks, `⌘K` Focus Composer, `⌘N` New Canvas, `⌘,` Settings, `⌘1` Fit All, `⌘⇧L` Tidy).
   - Add:
     - `⌘⌥B` (or `⌘\`) — Toggle Right Auxiliary Pane (`sidebar.right`)
     - `⌘⇧J` — Toggle Chat Dock Mode (Bottom Pill ↔ Right Chat Sidebar)
     - `⌘⇧D` — Open Data Panel in Right Sidebar
     - `⌘⇧N` — Open Active Canvas (or New Canvas) in New Window

---

## 7. Data Model & Persistence Schema Updates

All changes in `Sources/AuthCore/Models/CanvasModels.swift` MUST maintain **100% backward compatibility** with existing JSON files on disk (`decodeIfPresent` with sensible defaults):

| Struct | New Fields | Default | Notes |
|---|---|---|---|
| `BlockNode` | `customHeight: Double?` | `nil` | `nil` = auto-fit full content; non-nil clamped `140...1400` with internal scrolling |
| `CanvasDocument` | `isPinned: Bool` | `false` | Pins canvas to top of Left Sidebar |
| `CanvasDocument` | `isArchived: Bool` | `false` | Moves canvas to collapsed Archived drawer |
| `CanvasDocument` | `contextScope: CanvasContextScope` | `.fullCanvas` | `.fullCanvas` or `.branchOnly` |
| `CanvasDocument` | `dataItems: [CanvasDataItem]` | `[]` | Kaggle-style Data panel attachments |
| `CanvasSummary` | `isPinned: Bool`, `isArchived: Bool`, `dataCount: Int` | `false`, `false`, `0` | Tolerant decoder so old `index.json` loads cleanly |
| `Preferences` | `rightPaneVisible: Bool` | `false` | Replaces/migrates `terminalVisible` seamlessly (`terminalVisible` kept as fallback decode key) |
| `Preferences` | `rightPaneWidth: Double` | `420` | Migrates `terminalWidth` seamlessly (`320...820`) |
| `Preferences` | `rightPaneLastTool: String` | `"hub"` | Persists last opened tool (`hub`, `chat`, `terminal`, `data`) |
| `Preferences` | `chatDockMode: ChatDockMode` | `.bottomPill` | `.bottomPill` or `.rightSidebar` |

---

## 8. File Map (Modified & New Files)

### Modified Files
- `Sources/AuthCore/Models/CanvasModels.swift` — `customHeight`, `CanvasDataItem`, `CanvasContextScope`, `isPinned`, `isArchived`, `ChatDockMode`, `Preferences` right-pane fields.
- `Sources/AuthCore/Persistence/CanvasStore.swift` — add `dataDirectory(for canvasId: UUID) -> URL` under `~/Library/Application Support/Auth/Data/<id>/`, clean up managed copies on `deleteCanvas`.
- `Sources/AuthCore/Layout/TreeLayoutEngine.swift` — `minCardHeight`/`maxCardHeight`, `height(for:heights:)` honoring `customHeight`, `ResizeEdge` + `resized2D(...)`.
- `Sources/AuthCore/ACP/BranchContextBuilder.swift` (or new `CanvasContextBuilder.swift`) — full-canvas context + `<canvas_data>` + `<canvas_update>` delta injection + strict per-canvas isolation.
- `Sources/AuthCore/State/WorkspaceController.swift` — shared data store + `sessionKnownState` + `canvasId`-parameterized mutations + Pin/Archive/Fork/Data item management.
- `Sources/AuthCore/State/WorkspaceController+Streaming.swift` — integrate `CanvasContextBuilder` + `sessionKnownState` delta logic + explicit `canvasId` targeting.
- `Sources/AuthCore/State/WorkspaceController+Navigation.swift` — 2D `resizeBlock`, `resetBlockSize`, per-session viewport helpers.
- `Sources/AuthCore/State/WorkspaceController+Terminal.swift` — unify under right auxiliary pane open/switch helpers (`openRightPane(_ tool:)`, `toggleRightPane()`, `toggleChatDockMode()`).
- `Sources/AuthCore/App/AppDelegate.swift` — multi-window registry (`windowEntries`), `openCanvasInNewWindow(_:)`, key-window-aware menu validation & keyboard monitor, new shortcuts.
- `Sources/AuthCore/Views/MainShellView.swift` — use `WindowSession`, z-index isolation (`.zIndex(30)` TopBar, `.zIndex(25)` sidebars, `.zIndex(0)` canvas), integrate `RightAuxiliaryPane`.
- `Sources/AuthCore/Views/TopBarView.swift` — decluttered Top Bar, `⋮` menu button, `sidebar.right` toggle button.
- `Sources/AuthCore/Views/SidebarView.swift` — `PINNED` / `CANVASES` / `ARCHIVED` sections + updated right-click menu (`Open in Right Sidebar`, `Open in New Window`, `Pin`, `Archive`).
- `Sources/AuthCore/Views/Canvas/InfiniteCanvasView.swift` — AppKit `HitClippedView` wrapper, unconstrained auto-height card layer, safe culling, `CardFloatingToolbar`, drag-and-drop file drop target, auto-fading zoom pill, hide bottom composer when `chatDockMode == .rightSidebar`.
- `Sources/AuthCore/Views/Canvas/BlockCardView.swift` — auto-height `.fixedSize(horizontal: false, vertical: true)` fix, custom-height internal `ScrollView` + clipping, 8-handle 2D resize (4 edges + 4 corners + diagonal cursors), remove ugly text-only `Card Color` submenu.
- `Sources/AuthCore/Views/Components/ModelPickerPopover.swift` — keep popover open across provider/model/effort clicks until outside click / `Esc` / toggle.
- `Sources/AuthCore/Views/Components/AuthPopoverContainer.swift` — stabilize `NSPopover` updates across parent re-renders.
- `Sources/AuthCore/Views/Page/PromptComposerView.swift` — add dock-to-sidebar button + stable picker identity + attached Data count pill.
- `Sources/AuthCore/Views/Markdown/RichInlineRenderer.swift` — lightweight Unicode inline math prettifier.
- `Sources/AuthCore/Views/Components/CommandPaletteView.swift` — register new commands (`Toggle Right Panel`, `Open Data Panel`, `Toggle Chat Sidebar`, `Open Canvas in New Window`, `Pin Canvas`, `Archive Canvas`).
- `Sources/AuthCore/SelfTest/SelfTestRunner.swift` — add `SelfTestPhaseV2.swift` suite.

### New Files
- `Sources/AuthCore/State/WindowSession.swift` — per-window & split-canvas UI session state (`CanvasViewportSession`, `WindowSession`, `RightPaneTool`, `ChatDockMode`).
- `Sources/AuthCore/ACP/CanvasContextBuilder.swift` — full-canvas context builder, token budgeting, session delta synthesis, `<canvas_data>` formatting.
- `Sources/AuthCore/Persistence/DataMetadataSniffer.swift` — lightweight ≤8 KB streaming metadata/schema sniffer for CSV/TSV/JSON/TXT/folders/binaries.
- `Sources/AuthCore/Persistence/CanvasExporter.swift` — clean Markdown export for `Copy > Copy Canvas as Markdown`.
- `Sources/AuthCore/Views/Canvas/CardFloatingToolbar.swift` — floating 8-swatch visual color & action pill above selected card.
- `Sources/AuthCore/Views/Components/CanvasMoreMenuPopover.swift` — Antigravity-style `⋮` custom popover with inline submenus (`Rename`, `Pin`, `Archive`, `Split ›`, `Copy ›`, `Fork ›`, `Theme ›`, `Context Scope ›`, `Settings`, `Command Palette`).
- `Sources/AuthCore/Views/RightPane/RightAuxiliaryPane.swift` — unified resizable Right Sidebar container + Antigravity-style Hub Home launcher.
- `Sources/AuthCore/Views/RightPane/RightChatPane.swift` — dockable full-height Chat Sidebar synced bidirectionally with the 2D canvas.
- `Sources/AuthCore/Views/RightPane/RightDataPane.swift` — Kaggle-inspired Data panel (`Input: + Add Input, ↑ Upload`, `Output`, `Table of contents`).
- `Sources/AuthCore/Views/RightPane/RightSplitCanvasPane.swift` — live interactive second canvas inside the Right Sidebar.
- `Sources/AuthCore/SelfTest/SelfTestPhaseV2.swift` — automated verification tests for every V2 fix & feature.

---

## 9. Phased Implementation Roadmap & Verification Gates

Implement strictly phase-by-phase. **Every phase must compile cleanly via `./build.sh` and pass `--self-test all` before moving to the next phase.**

### Phase 1 — Critical Bug Fixes & 2D Card Resizing (Bugs 2c, 2h, 2f, 2b + Features 1a, 1b)
1. **Fix 2c & 2h:** Add `BlockNode.customHeight`, update `BlockCardView` (`.fixedSize(horizontal: false, vertical: true)` when `customHeight == nil`; clipped internal `ScrollView` when `customHeight != nil`), update `TreeLayoutEngine.height(for:heights:)` & `InfiniteCanvasView.visibleBlocks` safety margin.
2. **Fix 2f:** Add `HitClippedView` (`hitTest` clipped to `bounds`) around canvas layer + explicit `.zIndex` layering in `MainShellView`.
3. **Fix 2b:** Update `ModelPickerPopover` & `AuthPopoverContainer` so switching provider/model/effort never auto-closes the popover.
4. **Feature 1a:** Implement `TreeLayoutEngine.resized2D`, 4-edge + 4-corner handles, diagonal cursors, live reflow, and double-click size reset.
5. **Feature 1b:** Build `CardFloatingToolbar` (8 live color swatch dots + compact icons) above selected card; remove the text-only `Card Color` submenu from `.contextMenu` and replace with visual `Appearance & Color…` popover trigger.
- **Gate 1:** Build with `./build.sh`; add & run tests in `SelfTestPhaseV2` for `resized2D` (all 8 edges/corners + clamping), `customHeight` tolerant JSON decode, auto-height culling safety, and `HitClippedView` out-of-bounds hit rejection. Manually verify a 2,000pt-tall response card does NOT overflow and does NOT vanish on zoom-in, Top Bar clicks work with a card directly behind the Top Bar, and the Agent/Model popover stays open across multiple clicks.

### Phase 2 — Full-Canvas Context & Isolation Engine (Feature 2a)
1. Implement `CanvasContextBuilder.swift` with `<canvas_context>`, `<canvas_data>`, `<other_canvas_cards>`, `<active_branch_lineage>`, `<canvas_update>` delta injection, and `28_000`-char token budgeting.
2. Add `sessionKnownState` tracking and `CanvasContextScope` (`.fullCanvas` default) in `WorkspaceController+Streaming.swift`.
3. Verify strict isolation: blocks from Canvas B are NEVER accessible to `CanvasContextBuilder` when building prompts for Canvas A.
- **Gate 2:** Unit tests in `SelfTestPhaseV2` proving: (a) new root prompt on a canvas sees earlier cards on the same canvas, (b) warm session reuse injects `<canvas_update>` only for newly added cards, (c) Canvas B blocks NEVER appear in Canvas A's prompt, (d) oversized canvases respect the character budget without truncation crashes.

### Phase 3 — Decluttered Top Bar & Antigravity `⋮` Menu + Pin/Archive (Feature 2g part 1)
1. Add `isPinned`, `isArchived`, `CanvasExporter` (Markdown copy), and `forkSubtreeToNewCanvas`.
2. Declutter `TopBarView.swift` (remove Theme, Agent, Zoom `%`, standalone Terminal; add `⋮` and `sidebar.right`).
3. Build `CanvasMoreMenuPopover.swift` matching Antigravity's `⋮` menu layout with inline drilldown submenus.
4. Add `PINNED` and collapsible `ARCHIVED` sections in `SidebarView.swift` + transient auto-fading zoom pill in `InfiniteCanvasView.swift`.
- **Gate 3:** `./build.sh` + `SelfTestPhaseV2` tests for Pin/Archive persistence, tolerant decode of legacy `index.json`, Markdown export formatting, and branch forking.

### Phase 4 — Unified Right Auxiliary Hub, Dockable Chat Sidebar & Kaggle Data Panel (Features 2g part 2 & 2e)
1. Build `RightAuxiliaryPane.swift` with Antigravity-style Hub Home (search bar, tool list, collapsible resource counts) and seamless switching between `Hub`, `Chat`, `Terminal`, `Data`, and `Split Canvas` while keeping the live PTY terminal session alive across tab switches.
2. Build `RightChatPane.swift` + `ChatDockMode` toggle (`.bottomPill` ↔ `.rightSidebar`) with bidirectional card/message sync.
3. Build `DataMetadataSniffer.swift` (≤8 KB bounded reads) + `RightDataPane.swift` (`Input: + Add Input, ↑ Upload`, `Output`, `Table of contents`) + canvas drag-and-drop attachment + `<canvas_data>` injection into `CanvasContextBuilder`.
- **Gate 4:** `./build.sh` + `SelfTestPhaseV2` tests for `DataMetadataSniffer` (CSV headers, JSON keys, missing file graceful fallback, large-file ≤8 KB read guarantee), `CanvasDataItem` persistence & cleanup, `<canvas_data>` prompt injection, and `ChatDockMode` preference migration.

### Phase 5 — Multi-Canvas Split Sidebar & Multi-Window Support (Feature 2d)
1. Extract `WindowSession` and `CanvasViewportSession` cleanly from `WorkspaceController` (keeping all shared documents/streaming/agents in `WorkspaceController`).
2. Update `AppDelegate.swift` to support multiple independent `NSWindow` instances (`windowEntries`), `openCanvasInNewWindow(_:)`, and key-window-targeted menu & shortcut routing.
3. Build `RightSplitCanvasPane.swift` and wire `Open in Right Sidebar` & `Open in New Window` into both Left Sidebar right-click menu and Top Bar `⋮` → `Split ›`.
- **Gate 5:** `./build.sh` + `SelfTestPhaseV2` tests for two `WindowSession`s sharing one `WorkspaceController` (editing/streaming in one updates both without clobbering the other's viewport or selection). Manually verify opening Canvas B in the Right Sidebar AND in a New Window simultaneously.

### Phase 6 — Final Polish, Inline Math Prettifier & End-to-End Verification
1. Add lightweight zero-dependency Unicode inline math prettifier in `RichInlineRenderer.swift` (and verify copy-to-clipboard preserves raw LaTeX/Markdown).
2. Update `CommandPaletteView.swift` & macOS main menu shortcuts (`⌘⌥B`, `⌘⇧J`, `⌘⇧D`, `⌘⇧N`).
3. Run full verification:
   - `./build.sh` (zero warnings/errors)
   - `/Applications/Auth.app/Contents/MacOS/Auth --self-test all` (all legacy + V2 tests green)
   - `codesign --verify --deep --strict /Applications/Auth.app`
   - Live smoke test with both Antigravity (`agy acp`) and Claude (`claude-agent-acp`) verifying full-canvas context awareness across two cards on one canvas + zero leak onto a second canvas.

---

## 10. Pitfalls & Non-Negotiable Constraints

1. **SwiftUI `.clipped()` is NOT a hit-test clip on macOS:** Never rely on `.clipped()` alone to prevent canvas cards from intercepting clicks on Top Bar or Sidebars — always keep `HitClippedView` (`NSView.hitTest` bounded to `bounds`) AND explicit `.zIndex`.
2. **Never break `PageMorph.compute` finite clamping:** Page Mode trackpad zoom-out previously crashed on negative spring overshoot (`NaN` in `pow(charge, 0.85)`). Keep all morph & resize math guarded with `.isFinite` and `clamp(...)`.
3. **Never load attached Data files into RAM in Swift:** Users may attach multi-gigabyte CSVs, Parquet datasets, or folders to the Data panel. `DataMetadataSniffer` MUST read at most `8192` bytes via `FileHandle` on a background queue, and `+ Add Input` MUST default to `.linkedReference` (zero disk copy).
4. **Never kill the live PTY shell when hiding or switching tabs in the Right Auxiliary Pane:** Keep `TerminalSessionModel` alive across `Hub` / `Chat` / `Data` / `Split Canvas` switches; only terminate on app quit or explicit Restart Shell.
5. **Never break backward compatibility with existing saved canvases:** Every new `Codable` field must use `decodeIfPresent` with safe defaults so existing canvases in `~/Library/Application Support/Auth/` open seamlessly.
6. **Zero third-party dependencies & CLT-only build:** Stick strictly to Apple system frameworks (`SwiftUI`, `AppKit`, `Foundation`, `UniformTypeIdentifiers`, `QuickLookUI` if desired, `Darwin`). Do not add SPM packages or require full Xcode.
