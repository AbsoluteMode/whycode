# whycode for macOS

## Current decisions · 2026-12-18

Use these rules to review changes. Each row cites its decision in the project
audit. M refers to the main discussion and R to linked requests. C and E
refer to supporting examples. G1 identifies the follow-up to the audit (246.2,
revision 1). The rules describe acceptance criteria. A check in the source tree
does not by itself establish what is running in an installed app.

| Area | Acceptance criteria | Decision |
|---|---|---|
| Node cards | Match the agent heading, model controls and drag behavior across agents, Review and Report. Click the role button or body to inspect a check. Leave the corner free of decorative launch arrows. | R218, R229, R244 |
| Identity | Offer all 100 drawings by clicking an agent or worker mark. Preserve the title, wires and selection on reload. Dragging a worker mark still links a task. | M56, M192, R220 |
| Tools & skills | Each worker can have its own prompt, tools and skills. Session Recall is the only built-in tool in the picker. Keep old Code Review, Research, Test Plan and Git changes values readable but inactive. A saved skill or named check remains independent of that catalog. | R234, M176, G1 |
| Chat | Keep text selectable and scroll long drafts independently. Shift-Return inserts a newline at the caret. In a node prompt, Return also inserts a newline. Keep terminal commands runnable from supported code blocks in the interface. | M77, M80, M89, R210 |
| Orchestration | Collect missing inputs, ask Explorer for context when connected and delegate actionable work. Answer status questions directly. Keep the conversation available, report progress and queue clarifications with their attachments. Omit Restore Draft. | M91, M104, M148, M181, M189, M194, R250 |
| Worker progress | Start an authorized task immediately. Research before editing. Hovering over Working shows the worker’s actual checklist, including the current step. Keep the status readable against the animated field. | M78, M90, M171, M185, R246 |
| Task isolation | Give each code task a worktree, scoped diff and PR. Independent worktrees may run in parallel. Serialize writers that share the project checkout. Clean up the task worktree after a verified merge. | M99, M197, R246 |
| Context | Use reported occupancy for the context ring. If a smaller window cannot hold the current context, arrange compaction on continuation. | M95 |
| Consilium | Run two or more distinct models in parallel. Keep individual findings, have the leader synthesize one answer and resume the waiting caller automatically. Linked callers can see the preset name. | M121, M124, M125, M163 |
| Wires | Require a saved link and respect its direction. Provide four ports per card and on Tasks. A group link covers current and future workers without granting worker-to-worker communication. Route around other cards. Show direction by filling the dots, meeting in the middle for both directions. | M133, M135, M143, M145, M178, M179, R239 |
| Link controls | Preserve the three direction choices. Use icons for Create Trigger and Remove Link at all widths, with those labels on hover and keyboard focus. Use the broken connection between ports for removal. | M138, M169, R214, R224 |
| Triggers | Configure triggers separately from link direction. Support before or after Handoff, a UI-change condition and a shared Tasks link. Evaluate per task, including new tasks. A required pre-Handoff check must return a verdict before acceptance. | M139, M140, M142, R216, G1 |
| Handoff | Open one editable board with results, optional checks, images and next actions together. Preserve edits and allow dragging the whole board. Omit separate Details, Original report, report files and decorative corner arrows. The board supplies the available actions. The owner chooses. Research may finish without a PR. | M97, M98, M129, M130, M132, R221, R230, G1 |
| Handoff summary | Lead with the problem and result. Show one captioned picture at a time. Show observations beside it or in its place when the worker supplied no image. Keep the manual checklist in the transcript. Show named deliverables inline so the owner can inspect files without opening the editor. Editing preserves blocks and marks. | Owner, 2026-12-19 |
| Acceptance | Move the accepted task and its board out of the active view. Reopen that same board from Done and allow a follow-up to the worker. Make Handoff searchable in whycode and Session Recall. | M41, M153, M164 |
| Build | Merge & Build is an explicit user action on a service node. For conflicts, automatically return the job to the same worker. Continue the merge only after verifying the updated PR and required checks. Build from the merged revision. Separate merge errors from build errors and explain the next action without exposing raw command output. | M155, M156, M158, M160, M201, G1 |
| Restart | Apply a successful build immediately, preserve active harnesses and reconcile work, queues, drafts and results on reconnect. Never submit the same request twice. Keep cancellation, timeout and failure distinguishable. | M109, M154, G1 |

### Active requests

Decisions M96, M157, M174, M192, M199, C80, E12, R231 and G1 cover this section.

A saved link permits a request. Only work actually in progress shows a sender
mark. Use the same rule for Explorer, Review, Report, Consilium, Trigger Creator,
custom agents and Build. The sender on a Tasks link is the individual worker.
With Orchestrator → Worker, omit the mark. With Orchestrator → Explorer, use
the current Orchestrator drawing.

- Send dots along the wire. On arrival, show the sender's current mark **above**
  the receiving card. Keep its working surface clear of sender badges and labels.
  With Reduce Motion show the mark immediately and skip travel.
- Keep one mark per sender until its last active request ends. A short animation
  finishing, another sender leaving or a saved verdict cannot change that count.
  Keep a task's identity through a build even after it moves to Done.
- On success send the dots back. On stop, timeout or failure clear the affected
  mark and preserve the outcome separately. After restart reconcile live requests
  before restoring marks.

See the [regression matrix](Tests/DesignRegression.md) for checks and gaps.

---

## Design notes and proposals

**Proposal status applies to every item below without a decision ID**, including
dimensions, timings, colors and older prototypes. Earlier notes are retained as
design context. The current decisions above take precedence where they differ.


## Project controls · 2026-12-15

Keep the white workspace clear. Place the project controls beside the native
window buttons so the current folder remains visible without a sidebar.

- Start with **Add Project**. Once a folder is selected, show its name
  and a separate **+**. The project menu marks the current item with a check.
- Use the system font at 13 pt medium and a 28 pt hit area. Keep 4 pt
  between controls. Truncate long names in the middle to preserve both ends.
  Show paths for identical names so the user can distinguish them.
- Use #333333 over #F5F5F5 (11.6:1). Darken the entire button to #E8E8E8
  on hover and #D9D9D9 while pressed. Keep native keyboard navigation and
  menu behavior. Disable the controls while the picker is open.
- Use the macOS folder picker for selection and creation. ⌘O opens it and
  Escape cancels. An inaccessible folder leaves the previous selection intact.
  Use system transitions only.

## Project tabs · 2026-12-15

The user wants all open projects side by side, as in PyCharm. Horizontal tabs
replace the project menu above. Keep the white workspace and the same picker.

- Append on the right. Switching and reopening keep the order stable.
  Blue text on a blue tint and the selected accessibility trait identify
  the current tab; it has no line or outline.
- The active label has 6.2:1 contrast, the inactive label 8.9:1. Hover and
  press darken the name and close button independently. Each × has a reserved
  26 × 28 pt target so nearby labels stay still.
- Keep + outside the scrolling row. Reveal the selection when a tab becomes
  active or the window narrows. Switching is immediate with no custom animation.
- Closing the active tab selects its right neighbor, then its left neighbor
  when it was last. Closing the final tab restores the initial folder picker button.

## Orchestrator · 2026-12-15

Keep the title in the upper-left corner of the 240 × 128 pt block. Show
only Model, Reasoning and Context below it. The current values are mock
data. Use a dash when a value is unavailable.

The entire block is a drag target. Hover tints the block. The tint deepens
and the hand closes during a drag. The resting edge stays fixed.

## Project board · 2026-12-15

Keep the tabs fixed. Dragging empty space moves the view in either direction
without bounds. A faint grid of dots moves with the board and darkens on
hover and drag. Scrolling pans even when the pointer is over the block.

Store the view offset and block positions separately for each project.
The scope button and ⌘0 bring Orchestrator to the front and center it.

## Workflow · 2026-12-17

Keep Orchestrator, Explorer, Tasks and Consilium nodes inside one
rounded outline on the canvas. Grow and shrink it with their positions
so a drag never leaves a node outside. Keep the 14 pt title legible
at every zoom level. The frame lets pointer events pass through to the
board. Project tabs and the toolbar stay outside it.

After a drop, keep the block where the owner put it. Move covered nodes
to nearby free space with 24 pt clearance. Reserve untouched nodes and
visible boards first so the rest of the layout stays put. Apply this when
Tasks expands and when a saved layout opens with overlaps. Use a short
spring for the move and immediate placement with Reduce Motion.

## Board input · 2026-12-15

A click on empty space opens the focused discussion input up to 380 pt wide,
with a close button above it. A drag
pans the board. Start with one line and grow on wrap or Shift-Return. Near the
bottom, expand upward. Scroll inside the draft after ten lines or when
space runs out. Keep the first line steady while the field grows.

Use the same blue focus tint as the follow-up field. Fade the field in
and out over 160 ms. Ease height changes and thumbnail placement over
180 ms. Respect Reduce Motion. Keep model choice and send below the writing line.
Escape and the close button hide the draft. Each tab keeps its draft in memory.

Return starts a discussion near the click. Keep the question visible while the first drawing is pending.
Drag the title to move it, or any edge or corner to resize around its contents.
Tint the title on hover across the drag area. Dropping it onto a recipient
opens its composer. Sending captures the current version and attaches the live board.

### Board replies · 2026-12-19

- Set the question on the right in the same rounded frame as in task chat.
  Reserve space beside the board for the last question and answer. Keep them
  together so the reader can see what the conclusion refers to. Swipe up over
  the question to see an earlier exchange in place. Start with the short conclusion.
  Scrolling over it reveals the full Markdown reply in the same lane. Keep the
  shortcut back to the latest in the question menu. History stays private.
- The indigo dots at the left of the answer track the visible text, including
  in the full reply. They replace the right scrollbar. On a short answer they
  stay by the first line. Groups of four exchange places along arcs as the
  reader scrolls. Scrolling back reverses each turn. Reduce Motion keeps
  position tracking without the turn, easing or travelling highlight.
- Keep the question, answer and input on the right of each open discussion.
  Closing or reopening the board also closes or reopens its chat.
  Leave the workspace open for writing even if the answer fits in chat.
- Keep the draft, drawing and chat clear of the full Workflow frame and other boards.
  Reserve the right column when creating, moving or resizing the board.
  Leave neighbouring boards in place.
  Zoom the drawing and its entire chat together, including the gap, messages,
  input and controls. Compare the same discussion at 50%, 100% and 150%.
  The answer grows up to a scrollable limit.
- Give the model one place in the input. Show the Gemini mark and family there.
  Keep full names in the picker. Show the selected Gemini level on hover and to VoiceOver.
  During a request replace Send with a stop square and progress ring. Keep a
  progress ring in the board title. Cancellation preserves newer drafts.
- Start with the direct answer. Keep explanations intact and use arrows only
  for meaningful relationships. A sequence, comparison or interactive example
  has one editable Markdown source. Keep a screenshot, page or clip beside
  the claim it supports. Revise the relevant passage in place.
- The grid continues through the discussion. A faint dotted perimeter marks
  the boundary between writing here and starting a new discussion outside.
  Text sits directly on the grid, with 20 pt headings and 16.5 pt body on
  24 pt lines. Hover shows the movable area. Selection and editing use tint.
- The title keeps text, drawing, attachments and animation tools at window
  scale. A click on blank paper places the caret. Empty drafts leave no object.
  Let text grow, keeping manual notes, files, images and ink anchored.
- Separate defined sections into movable pieces. A disclosure opens the
  remaining paragraphs, preserving the original Markdown. Keep the full
  source available when an existing layout constrains growth.
- File pins show the file or a local preview. Web pins always show the host.
  Never contact a site before the reader explicitly opens the link.
- Playback starts on request. Movement explains changes between frames.
  Match each object to its destination by shape and color. With Reduce Motion
  show the same states as still frames. Keep the caption and transport together.
- Selecting notes shows Ask and Arrow. Name the selection by the field so the
  scope is visible before sending. Escape clears it. Use a light accent on updated
  notes and reserve the strong stroke for selection.
- Measure Markdown for new notes. Let edited notes grow and make room
  in the same column. Keep images and hand-drawn annotations in place. Keep a reply together as one undo step.

## Tasks · 2026-12-15

Align Tasks with the top of Orchestrator, 24 pt to its right on first open.
Keep Tasks at 720 × 360 pt to fit the six cards. Use the
same outline, title and drag behavior so both blocks feel alike. The block
being moved comes to the front when they overlap.

Show only the title on each of the six sample cards. Keep the two columns.
Dragging any card moves the whole Tasks block.

## Task card · 2026-12-16

Tasks holds two tasks in their full form and nothing else; the title-only
sample cards are gone. The data is still a sample.

- The whole card is a dark field (#121213, 12 pt corners) of dense dots,
  4.8 pt apart. A large soft patch of light flows across them and does not
  repeat; the lattice itself sways slightly.
- The text sits on the field: the title (16 pt semibold, white 96%), the
  agent (12 pt, right, white 62%) and one line on what the agent is doing
  now (14 pt, white 80%; a description, never a shell command). The task's
  id is never shown; it tells apart two tasks with the same title.
- The bottom row holds the current change on the left ("PR 142 +214 −38
  6 files", or "Diff" before a pull request, or "No changes yet"). The right corner stays empty.
- Button plates are 94% opaque with a fixed hairline edge. On a dark
  card the gray level rises from 19% to 29% on hover and 36% on press.
  On paper it falls from 98.5% to 88% on hover and 79% on press.
- Three things keep the content readable at any moment. Two calm strips,
  the top 128 pt and the bottom 52 pt, where the light never exceeds 20%.
  A scrim of the ground color (72%) over the same strips, fading toward
  the middle. And the pointer's pull, which drops to a tenth over the
  strips, so resting the pointer on text never floods it. The grain lives
  in the band between.
- A card is dark (#121213, light dots) or paper (#F3F3F0, ink dots in the
  same hues, deepened). Text is white on dark, black on paper; every text
  color keeps at least 4.5:1 against its ground, plate labels 7:1.
- Motion carries the phase, without a label.
  - Working: the light flows at full speed.
  - In review: half speed, and a band sweeps across.
  - Needs you: gathered toward the bottom-right, above the buttons, almost still.
  - Discussing: the field stays dark and is not redrawn.
- Color carries the task. Each task has a primary and a secondary color;
  the third dot hue sits between them, lifted toward white. Two palettes
  exist so far: indigo (blue and violet) and lagoon (teal and amber).
- Hover: the light leans toward the pointer within about 58 pt and follows
  it with a short lag; the pull fades in over ~0.3 s and out over ~0.6 s.
  Under the text the pull is halved.
- The idea of a dot field lit by moving light comes from the image
  placeholder in Gemini; the palettes, the phases and the motion are ours.
- VoiceOver reads the title, the phase in words, the activity and the agent.
  Reduce Motion freezes the light.
- The whole card still drags the Tasks block.

## Orchestrator card · 2026-12-16

The card says what runs the orchestrator, and every choice on it comes
from the harnesses themselves, never from a fixed list. A harness is an
agent program on this Mac: Codex, Claude Code, Antigravity.

- Under trial (2026-12-16): three looks, switched from the card's context
  menu ("Card look"), until the owner picks one. All show the same four
  choices and draw the whole 240 × 176 block themselves.
  - **Passport**: the model is the headline (21 pt); under it one quiet
    line, harness · reasoning · speed, each a menu.
  - **Console** (default): the model (19 pt), then reasoning as a row of
    ticks, one per level, taller the harder it thinks; the chosen one is
    the tall dark one and a click on a tick sets the level.
  - **Grain**: the task cards' dark grain ground in a neutral palette,
    reasoning and speed as plates at the bottom.
- The harness is shown by its logo and name. The logo is the icon of the
  harness's own app on this Mac (Codex, Claude, Antigravity), read at run
  time, never bundled; without the app, the first letter stands in.
- Speed is drawn as bolts, the sign people know: an outline bolt for
  standard, one filled bolt for the first faster tier (Fast), two for the
  next (Ultrafast). A click steps to the next speed the model has; the
  tooltip says it in words.
- 2026-12-16, owner's pick: **Grain** is the default look; reasoning and
  the context window are sliders in the card's own ink (thin track, filled
  part, knob), value on the right, both in one dark plate over the grain.
  Reasoning stops at the model's levels, shown as dots. The window moves
  in 8K steps from 256K (or the model's own size, if smaller) to the
  maximum, catches the model's own size when near it, and replaces the
  earlier two-item menu. Console uses the same sliders in place of ticks.
  Hypothesis, not checked: that Codex accepts any window in that range;
  nothing runs the orchestrator yet.
- 2026-12-17. On Grain cards the reasoning bars, context ring and speed
  bolts keep their positions. The worker opens a single slider below the
  row. The orchestrator opens it above. Crossing between icons changes
  the control in place. Dragging locks the active slider until release.
- 2026-12-16, owner's direction, replaces the logo row above the card and
  the system menus: a click on the harness opens our own dark picker with
  one row per harness, its logo, its name and under the name its weekly
  limit as a bar with a percent, and nothing else; a click chooses. A
  click on the model chip opens the same kind of picker with the model
  names; older models open under "More". There is no Refresh anywhere:
  the app re-reads the limits every five minutes and when a picker opens,
  and the model lists once a day. Speed reveals its name beside the
  bolt. The slider has a blue fill, a white knob and a fixed area on the
  right for its value. Hover and drag change the track shade. Focus shifts
  the filled track toward indigo and tints the rest blue so it reads at
  both ends. Keep the track and knob free of rings in every state.
- Harness picker lines stand in one grid (owner: the first version looked
  disorderly): bar 96 pt, percent, then the time left until the reset as
  "3d 14h", each in a fixed column; Antigravity's two limits are named
  above their bars, not beside them. The time left is counted again every
  minute.
- Small things that open on a click answer the pointer (owner, 2026-12-16):
  the harness label and the model chip rise 1 pt, grow 5% and light up,
  the harness label also gets a soft plate behind it; the cursor becomes
  the pointing hand. They stay lit while their picker is open.
- Orchestrator chat (2026-12-16): a chat button at the card's bottom right
  (bubble, with the task cards' scribble while a reply is unsent) opens
  the same window a task's chat opens, growing out of the card, with the
  orchestrator's grain around it. The window is the chat alone: no
  diff, Note or Board. Keep the chosen model, effort and context visible.
  Reconnect to an active conversation on restart. [M109]
- All chats share one rounded reply field. The plus on the left adds files.
  The send button on the right lights up when there is something to send.
  Both buttons respond to hover. Tint the field blue while typing and keep
  its edge unchanged.
- Claude Code's fast mode is paid from extra usage credits: the speed chip
  says "Fast · extra credits", its tooltip warns before it is turned on,
  and when the account has no extra usage turned on (read from Claude
  Code's saved usage reading) the bolt is struck through and cannot be
  turned on.
- Send and Stop are one button (2026-12-16): with nothing typed while an
  answer is coming, the send button is a stop square. Stopping keeps what
  has arrived, adds "Stopped.", and the conversation goes on. The reply
  plate and its two buttons have squarer corners (10 and 7), by the
  owner's word.
- Superseded by the canvas menu (2026-12-18, below): the toolbar to the
  right of the project tabs is one entry. The canvas always starts below
  the controls.
- Settings → Default models: one card per kind of node, Orchestrator and
  Task, the same card the board uses, so harness, model, reasoning, speed
  and window are set the same way. Every project follows these until
  something is chosen on its own card; from then on that project keeps its
  own choice.
- New task slot: always after the last task, a dashed plate with a plus.
  A click opens a draft for the first request.
- Task grid (owner, 2026-12-16, replaces the narrow slot): every task card
  is 338 × 298, the size the cards were made at; three stand in a row and
  the next go to the next row; the Tasks block grows with them. The
  new-task slot is the next card's place at the same size. How many stand
  in a row will be the owner's choice later; for now it is three.
- A task made by hand is not a card until its first request is sent: the
  slot opens a chat for a task that is not on the board; closing it with
  words typed leaves the slot saying "Unsent request". An untitled task is
  headed by the first line of what was asked first ("Untitled task"
  squeezed to "Unt" in a narrow card and told the owner nothing).
- 2026-12-17. On contact, twelve dots leave the sender, light up a
  patch of the board and settle into the receiving card. A wave travels
  through its grain. A task update targets its own card and lights its
  edge. A new task arrives in the next slot, where a glowing edge reveals
  the card as its title and request are written. Connections follow drag
  and zoom. Traffic settles after arrival. Saved links remain visible. [M134, M145]
- Worker on the task card (owner, 2026-12-16): under the title the
  worker's harness (logo and name) and model are chosen the same way as on
  the orchestrator card, with the same three chips for reasoning, window
  and speed. A task follows the default task model until something is
  chosen on its card.
- Favourite models (owner, 2026-12-16): every model in the list of
  models has a star, starred ones stand first under "Favourites", with
  their harness's logo, and stay in their harness's list too. One list
  for the whole app, not per task.
- GitHub on the task card (owner, 2026-12-16): the change line at the
  lower left starts with GitHub's mark. "PR 142" opens the pull request in
  the browser (address from the project's own remote); the numbers, and
  the whole line where there is no pull request, open the changes window.
- Changes window: over the dimmed board. Header: the branch, what it is
  compared with, totals. Left: changed files under their folders with a
  status dot and counts. Right: the file's lines with both line numbers,
  green and red grounds, and a stronger mark on the part of a line that
  changed. Use the individual task worktree and its base revision, including
  local changes and new files. [M99, R246]
- A project is a Git repository. Code tasks work in
  worktrees, so a plain folder cannot be a project. The plus offers two
  ways: choose a repository on this Mac (any folder inside one opens its
  top folder; a folder in no repository is refused with the reason), or
  make a new private one: name and place, then `git init`, a first commit
  and `gh repo create --private --push`. If GitHub cannot be reached the
  repository stays local and the popover says why.
- How the orchestrator signals: with every request it is told the tasks on
  the board and two lines it may write, `@task new: title | request` and
  `@task N: status`. Those lines are taken out of what the chat shows and
  sent down the link once the answer is whole.
- The pinned panel stands 6 pt off the window's top and 16 off its right
  edge: against the very edge it looked stuck to the corner (owner).
- Context window [M95]. Fill the ring from reported usage. Keep unknown
  usage distinct from zero. When reducing from 500K used to a 300K window,
  apply compaction to the next continuation of that conversation.
- Weekly limits: above the orchestrator, riding with it, one logo per
  connected harness and nothing else. Pointing at a logo shows a bar and
  a percent of the weekly limit used; no five-hour limit, no reset time,
  no words. Antigravity has two weekly limits, so its bubble has two
  named bars. The bar turns red from 85%. Figures are each harness's
  own, read without calling a model: Claude Code's saved reading,
  the latest Codex session log, `agy -p /usage`. Read on
  appearing and every five minutes; a week that is over or a harness
  that says nothing shows "No weekly reading".
- The choice is kept per project and is refitted to what the harness
  offers now: a model that is gone, a level the model lacks or a speed it
  lost fall back to the harness's own defaults.
- Detection asks each program, in the owner's login shell, and runs no
  model: `codex debug models` (models, reasoning levels, service tiers),
  `agy models` (one id per level, folded into one model with levels), and
  Claude Code's `initialize` control request with hooks off and nothing
  saved (models, effort levels, fast mode).
- Speed is the harness's paid faster way to run a model: Codex's service
  tier ("Fast", "Ultrafast"), Claude Code's fast mode. Standard is always
  offered; the tier's own note is shown in the menu.
- Answers are kept between launches and asked again when older than a
  day. The Harness menu has "Refresh" for each harness on its own; the
  card has no refresh button. The line under the rows reads
  "9 models · checked 2 min ago", "Checking Codex…", or what went wrong.
  A harness that fails to answer keeps the models it last reported; one
  that is not installed is listed as such and cannot be chosen.
- Models the harness keeps out of its own picker are under "More".

## Board zoom · 2026-12-16

The board zooms from 25% to 150%, kept per project. A pinch or ⌘ with the
wheel zooms around the pointer: the spot under it stays put. ⌘− and ⌘= step
by a quarter around the middle. Near 100% the zoom snaps to it. Choose Actual Size in the canvas menu or press ⇧⌘0 to return to 100%.
Blocks, cards and the dot grid zoom
together (below 50% every other dot is dropped); the task chat window does
not zoom. Dragging a block keeps it under the pointer at any zoom.

## Grain per task · 2026-12-16

Every task's grain is its own. A seed from the task's id turns and moves
the place where the card looks into the noise and shifts its clock, so two
cards side by side differ in pattern, in the direction the light flows and
in timing, and never move in step. The seed is stable: a task looks the
same after a restart. Color still names the task, motion its status.

### Worker states on the canvas

A single lattice changes shape as the task progresses. Two pools of light meet during discussion.
A moving wave shows work, a sweep shows verification, and a clock marks a dependency.
Pause, question and Handoff use two bars, a question mark and an envelope.
Click the symbol itself. The checkmark plays once after acceptance, has no action and fades
with the card. The receipt is already stored in Done during that animation.
Reduce Motion keeps each symbol still.

## Grain drawing · 2026-12-16

The grain must never cost smoothness. Measured on the owner's Mac with two
cards on screen: 107% of a core when every dot was a circle filled on the
CPU in an unoptimized build; 49% with compiler optimization, light sampled
on a coarse grid and dots batched into 72 fills; 13% with the dots drawn
by a GPU shader. The shader is what ships.

- `Sources/Grain.metal` draws the grain per pixel and follows `GrainField`
  step for step: the same lattice, sway, light, calm strips, pointer pull,
  hues and edge fade. Change the two together.
- `GrainField` stays as the checked description of the picture and as the
  fallback when the compiled shader is missing: it draws the same thing on
  the CPU through the fast path (`batches()`).
- A card behind the chat window holds its last frame instead of animating.
- The app is built with `-O`.

## Task chat · 2026-12-16

Task chat opens over the board. Keep unsent replies when closing it.

- The task title opens it. The window is 640 × 520 pt, centered on the
  board, never closer than 24 pt to its edges. A window inside the block was tried first and
  rejected: it could grow only sideways and left four lines for an answer.
- It grows out of the card's outline with a spring (0.46 s, damping 0.84):
  first the ground of the card's color, then, in the second half, what is
  on it. The window is laid out at full size from the first frame, so no
  text reflows or hangs half-covered. The board dims to 14% black behind
  it. Reduce Motion replaces the growth with a fade.
- The window is the same card, larger: the same grain, 16 pt corners, a
  soft shadow. The chat sits in the middle, up to 560 pt wide, on a plate
  of the card's ground (93%, 12 pt corners, hairline edge); the grain
  stays alive on both sides.
- Title, activity, model and close control sit at the top. The footer keeps the change and task action.
- The chat opens at the latest exchange without padding short turns to a full page. The owner's request
  sits on the right in its own frame (14 pt, a plate with 14 pt corners
  and a hairline edge, at least 64 pt clear of the left side); the agent's
  answer runs free on the left below it (14 pt), or reads "No answer yet". The
  rest of the conversation waits right above it, oldest first, and the
  wheel scrolls through all of it; a long explanation scrolls the same
  way. While the window is up, scrolling belongs to the chat and the board
  does not move.
- Agents write Markdown out of habit, so an answer is shown formatted,
  never as raw marks: headings (17 / 15.5 / 14 pt semibold), bulleted,
  numbered and task lists nested by 16 pt, fenced code on a plate
  (12.5 pt monospaced, its language above it, long lines scroll sideways),
  quotes behind a 2 pt bar, rules, tables with a ruled header, and inside
  text bold, italic, strikethrough, `code` and underlined links. Text can
  be selected. Marks the chat does not know stay as typed, and an answer
  cut off mid-way shows what has arrived. `make markdown-preview` renders
  any Markdown file the way the chat shows it.
- Every code block has **Copy**. After a copy the same button reads
  "Copied" for a moment and then becomes **Terminal** for 20 s: it opens
  Terminal in the project's folder, for running the copied command by
  hand. Copy puts exactly the code on the clipboard.
- A shell block (bash, sh, zsh, shell, console) also has **Run**. It runs
  in the owner's login shell, in the project's folder, in a terminal of
  its own, only at the owner's click. Its output shows under the code
  (150 pt, follows the end), with a field to answer whatever it asks. When
  the command switches echo off (sudo, a secret prompt) the field becomes
  a password field and takes focus; what is typed there is never shown or
  kept. **Stop** ends it; the end reads "Done" or "Failed, exit N". A run
  outlives scrolling and closing the chat.
- Wide tables and long code lines scroll sideways and fade at the right
  edge. A quote holds blocks of its own. HTML comments and details
  wrappers are hidden, `<br>` breaks the line.
- Files go on a message by the paperclip, by a drop anywhere on the chat,
  or by ⌘V (copied files, or a copied picture such as a screenshot; copied
  text still pastes as text). Up to 12 per message; a message can be files
  alone. They show as previews only, never with a name: 56 pt tall inside
  the reply field above the words, or 30 pt beside them on short canvases
  (a cross on hover takes one off), 84 pt
  tall on the right above the sent request. A click on a picture or a
  document opens the system preview; a sound plays and pauses right on
  its tile; a video opens in the player. The name is in the tooltip and
  for VoiceOver.
- The system scroll bar follows macOS preferences. The rail on the right shows one
  2 pt line per request, oldest on top, the latest 24. The exchange that
  takes most of the view has the long, bright line (18 pt); every other
  line is 10 pt plus up to 8 pt by the square of how much of the view its
  exchange takes next to the leader. So while one exchange leaves and the
  next arrives, one line shortens as the other grows, and at the handover
  they are equal. A click on a line scrolls to its exchange; its tooltip
  is the request. When space runs out, the rail scrolls within the transcript height.
- Below is the reply field (14 pt, one to seven lines, focused on opening).
  Return sends. Shift-Return inserts a newline at the caret. Long drafts scroll independently.
  In the node prompt both keys insert a newline. Expand for a larger editing sheet sharing the node draft.
  Blank text is not sent.
- Leaving: a click anywhere past the window, its close button, or Escape.
  A click inside the window, on the chat or on free space, keeps it open.
  A window on its way out takes no clicks, so the board answers at once.
- A reply typed and not sent is never lost by leaving: it stays with the
  task and is back in the field on return. A scribble by the title marks the unsent draft.
- The worker gets the output format on start. A blocker prompts for an answer in the same chat.
  The worker implements, reviews its diff, corrects issues and gives the owner steps for acceptance.
  For visual changes use a focused, isolated preview to capture the actual result.
  Leave full builds and system tests outside the worker. A test report is optional.
  The envelope focuses the editable Handoff beside Workflow. The wire connects the
  task socket to that board, even when the owner pans back to Workflow. Only the
  current turn carries actions. Place them and the shared draft below its title so
  they move and fold with their evidence. Show reviewer selection and API consent
  inline to keep the owner on this board. Keep the worker's report in the task record.
  [R230, G1, owner clarification 2026-12-18]
  Let the worker choose rows of up to four units, with optional double width.
  Measure Markdown and images to align related evidence without guessing coordinates.
  Reflow existing content only on Arrange Blocks. Leave freehand marks in place.
  Accept free placement by local key, bounded frame and optional group or rightOf reference.
  Older layouts use one to six rows of one or two blocks. Only the app assigns identities and
  opens declared local image artifacts. Board content never grants permissions or runs actions.
  Place captions and arrow ends relative to the fitted picture. Keep image markup on export.
  A revision names its previous worker turn. Copy the board, preserve owner changes and deletions,
  and put conflicting proposals beside it. Import as one undoable change. Keep earlier versions.
  If a layout or image cannot be imported, keep the review available. Invalid report content keeps
  the task open. Completed boards remain available in Done.
  The board determines available actions from the task state and its links. Ignore old worker rankings.
  Only linked, available Review nodes qualify. Show the API route before sending.
  Keep manual reruns for other checks beside the evidence. Show only the current Handoff for
  each active task. Retain prior boards and their annotations for revisions and Done.
  The whole feedback field accepts input, including its padding. Center the first line and
  placeholder vertically and grow the field before scrolling. Return inserts a line and
  Send to worker submits the shared task draft.
  Merge PR requires the verified task commit and approvals. Finish handles research without a PR.
  For whycode targeting main, Merge & Build starts the Build service in Workflow.
  Only the owner initiates it. Build has no model or peer permissions. Show the
  task identity, PR, progress and installed revision. In the whycode PR Handoff
  offer worker feedback, Merge & Build and Diff, including after an interruption.
  Run conflict checks and PR publication within that queue entry. When a conflict occurs,
  the same task worker resolves it before revalidation and automatic continuation.
  Keep one active merge through resolution and checks. Show the waiting count
  on Build and each waiting position on the task and Handoff. Install after
  the queue drains so restarting cannot interrupt another approved merge.
  Orchestrator follow-ups to an open PR choose interrupt or queue. Interrupt
  invalidates the current revision. A live Merge & Build request can continue
  on the same PR after the last correction publishes and passes fresh checks.
  Queue preserves the current approval and releases one new task per confirmed
  merge. Keep the worker's configuration and the original messages with files.
  Once the merge command has been sent, wait for GitHub's result before editing.
  [M155, M156, G1]
- Start a new task on send or authorized creation. A queued clarification
  belongs to its worker even across a restart. [M78, M109, M181, G1]

## System theme, node cards and worker patterns (2026-12-16)

- The board follows the system appearance: white paper in light, near-black in dark. Its greys are written once, as on the light board (`Color.paper`), and mirrored for the dark one. Why: one place to keep the two boards in step.
- A node's card (Orchestrator, each task) is always the opposite of the board: black cards on the white board, white cards on the black. The board sets `nodeSurface`; a task has no ground of its own. Why: the owner's rule; nodes must stand out from the board on either theme.
- **Proposal**. Evaluate dark settings and changes panels separately. No global
  color override for pickers has been approved. Check contrast on both surfaces.
- Show the chosen agent mark immediately before its title, including in chat.
  Reserve each drawing by ID. Different drawings can share a color. [M56, M192, R244]

## A run outlives whycode (2026-12-16)

- The orchestrator's Codex run is started on its own: the request is read from a file and the answer written to a file in the per-project journal. Quitting whycode does not end it.
- The chat, the Codex conversation id and the run under way (process number, when it began, which request it answers) are kept there. On start whycode reads them, looks whether the process is still alive, reads the answer from the file, and goes on. A process is taken for ours only if it began at the recorded moment.
- The orchestrator can reconnect to a running process. Worker transcripts and drafts persist independently.

## Harness connections · 2026-12-16

- Keep the existing default cards above three aligned connection rows in the dark 524 pt settings popover. Status belongs beside the logo so it remains visible without opening a picker.
- Claude Code alone switches between Subscription and OpenRouter API. Selecting API opens a secure field. Connect validates before changing the route, Cancel keeps the previous route, and removing the Keychain item requires confirmation.
- The worker’s first chat, the harness menu and all Consilium selectors offer Subscription and API. Choosing a tab filters the available models. Picking a model sets the route for that agent. Preserve the full model ID so an unavailable connection cannot silently change who pays.
- Show a dollar amount in place of Claude’s weekly bar when using OpenRouter. A key cap can exceed the account balance. Display the lower figure when both are known and label a cap on its own explicitly.
- Label the card Claude API when it can incur charges. Never choose that route as an automatic fallback. The worker receives recent task context on each send. Keep review and editing permissions separate.

## Explorer · 2026-12-16

- Explorer starts below Orchestrator. Their widths match and the lower edge lines up with a single row of Tasks. On older boards, leave room for any moved Tasks. Save the new position per project.
- Apply [Active requests](#active-requests)
  to Explorer too. Use the caller’s selected icon above Explorer and preserve
  the controls inside the card. [M96, R231, E12]
- Explorer starts each project at High reasoning. Clicking anywhere on the level button cycles through Low, Medium, High and Extra high. Hovering reveals the board’s four-stop slider above the button so its label stays under the pointer. The selected level applies to the project's next search.

## Consilium · 2026-12-18

- Show the active project preset in the editor and on an idle Consilium card. Keep its name separate from the node’s own name. Only linked senders see this label.
- Keep the leader visible on the card. The second row shows one other participant and a count of the rest. Use the participant menu to reach each model without resizing the card.
- A linked requester waits for one conclusion. Keep all independent reports available in the node history or the Handoff check. Confirm the number of paid launches before starting.
- During a request show the current step, recipient and elapsed time above the chat composer. Keep the transcript stable for someone scrolling through earlier replies.

## Saved skills · 2026-12-18

- Keep Session Recall separate from Skills. One supplies project data, the other supplies instructions. Selecting a destination and attaching a skill are separate from saving it.
- Put Add skill above the list, even on an empty board. The whole name row toggles attachment. A separate pencil opens the editor without changing the selection. Disabled destinations leave library editing available.
- Show the name and Markdown instructions before saving. Keep import, validation, cancel and save visible. Use the same focus fill and button feedback as the node builder. Confirm deletion because the library is shared across projects.
- Keep multiple attached skills behind one count on the task card so they cannot crowd the other controls.

## Project nodes · 2026-12-17

- Nodes opens a project library and a builder at window scale. Show the role, model, tools and instruction together. The inspector connects to individual tasks. Dragging either end of the link also connects a task. Show traffic while the request travels and when the reply returns.
- A Review requires explicit approval for the latest task conversation. A Report is advisory. Return to worker adds findings to an editable draft. Preserve the task's replies and latest checks when moving it to Done. Keep reusable nodes on the canvas.
- Design Review runs before Handoff. Show the Before Handoff tag in its settings and keep the check out of the acceptance controls. Respect scope, paused links and API consent. Send actionable findings back to the same worker automatically for one correction, then present the final result. Design findings do not block Merge & Build. Other required reviews still need approval.
- New task workers can edit by default. Keep access controls out of chat. Only writers to the shared checkout wait for each other. Independent task worktrees can run concurrently. [M99] Explorer, the orchestrator and project review nodes stay read-only. Distinguish shared project changes from a task-specific patch.

## Empty canvas and agent builder · 2026-12-17

These decisions supersede the fixed Orchestrator and Explorer cards.

- Keep Tasks and its New task slot inside Workflow even before the first task and after the last task moves to Done. The slot is not a worker. Only saved tasks, checks and agents appear in the roster.
- **Node** opens the palette. **New Node** opens one editor with **Single** and **Consilium** modes. Tasks start in Workflow. **Worker** edits the shared project prompt in place so every task can use it without creating a separate chat. Save applies it to future turns. Back or close discards the draft. Existing Review and Report nodes remain accessible on the canvas only.
- Selecting an agent preset replaces the palette with a single editor. Start with identity and billing, then skills and data, then permissions. Keep the inspector at window scale and allow vertical scrolling.
- Orchestrator and Explorer are starting configurations. A name or skill grants no rights. Worktree access, Harness Link direction and task creation each have their own control. The agent card shows the effective access before the owner gives it work.
- Use one outlined model chip on all agent and task cards, including compact Explorer, so the same action is always recognizable. Keep the 26 pt height, 9 pt horizontal padding, 12 pt medium label and 8 pt corners. The task chat keeps its harness logo and combined picker.
- Keep the left rosette. At rest a single soft band breathes every six seconds. During a conversation two waves approach and part. Blend their brightness over 0.94 seconds, including when a turn stops early. With Reduce Motion show the still pattern for each state. The speech bubble expands the card into a centered chat. Click a node or worker icon on the card or in chat to change the artwork even during a run. Drag a worker icon to connect the task as before. Right-click the card to edit agent settings when idle. The request travels to the recipient, then back to the caller. The inspector remains usable with reduced motion.
- Use project-local IDs for routing. Permit one addressed peer request and one reply per owner turn. Peer turns always read only. The owner approves a paid recipient. Do not retry or select another model automatically. Explain why a request could not be forwarded. Keep the original message and attachments in history.
- An orchestrator with task creation and send permissions can queue one clarification for a linked Worker. Show delivery status in the original conversation. Start the next worker turn only after the current turn finishes and the owner approves any paid call. Restore queued work on restart, reconcile deliveries and surface stopped work explicitly. [M109, M181, G1]
- A saved reply-only node accepts requests from its owner or peers. It cannot initiate a peer request. Session Recall shares matching project excerpts only when chosen as context.

## Node editor details · 2026-12-17

The owner should recognise a node, check which model will run it and see exactly what it can do before saving.

- Keep the palette in the top-right shelf. Each option has one full-width hit area. Use a short fade and scale at that corner so changing pages keeps the pointer near its target.
- The identity area uses the card’s own static dot field. Dim the name area and put model and billing on a dark strip to keep the texture away from small labels.
- Keep all 100 icons in the same 10 × 10 grid on cards and in the agent editor. Mark the current icon with a checkmark and dim unavailable ones. Reserve each drawing by ID, even when other icons share its color. Recheck availability on save.
- Keep the model name and billing source together. Choosing the same model preserves its reasoning level. Use a stepped track and a menu for the same value. With limited width keep the menu.
- Use a checkmark for each independent skill or source. Show Prompt on demand for agents and always for checks, which need a prompt. Editing a skill leaves file access and messaging unchanged.
- The context hint describes the data sent to the model. Reserve its row so selecting Session Recall leaves the controls below in place.
- Use one sliding selection per exclusive permission and a separate switch for task creation. Keep an explicit read-only reminder for incoming requests.
- Pin actions below the scroll area so the owner can save with long instructions. Show the cause of a disabled save beside it. Keep deletion separate with a confirmation.
- Below 380 pt, stack capabilities and put billing below the model name. With less than 270 pt of available height, drop the title bar and keep Back or Cancel reachable.
- Hover takes 110 ms, press 90 ms, selection 150–180 ms, and instruction disclosure 190 ms. Respect Reduce Motion for changes of position, symbols and magnification. Every choice keeps its text and state when motion is off.

## Control focus and pointer feedback

- Never add, brighten, thicken or dash an outline on hover, click, press,
  focus, selection, drag, drop targeting or resize. Keep existing structural
  edges fixed. This applies to custom drawing and native controls too.
- Change the fill or color across the full hit area. Deepen the response
  during a press or drag. Choose the shade for the actual surface since a
  card can have the opposite theme from the board.
- Use `controlStyle` or `controlFocus` from `ControlFeedback.swift`. Reuse
  `focusFill` with an existing focus binding and `fieldBorder` for text input.
  Keep the blue focus tint visible on selected and inverted buttons. Keep
  selection identifiable by its own fill, text color or checkmark.
- Preserve keyboard navigation and activation when suppressing system rings.
  Keep feedback layers inside the control and let input pass through them.
  Dim disabled controls and suppress their interaction feedback.
- Check light and dark surfaces at rest, on hover, while pressed or dragging,
  after release, with Tab focus and while disabled. Include selected controls,
  both slider endpoints and drag destinations.

## Free boards · 2026-12-17

- Boards lives in the canvas menu. Its examples appear only
  when chosen. Start them side by side above Workflow and leave the right
  of Workflow available for handoff pages.
- A board follows the bounds of its blocks. Keep its header legible at every
  zoom. Drag a title to move its whole board or one block. Folding preserves
  the original size. The surrounding space passes drags through to the grid.
- Leave the bottom right corner of every block free of icons, including when
  selected or hovered. The resize cursor and the block border signal resizing.
- Keep Markdown selection and scrolling inside notes. Use the same camera
  as Workflow and keep the current view when a background task appears.

## Board tools · 2026-12-17

- Use the existing board header to start drawing. On a narrow board, keep the
  pencil and picture visible and shorten Add Note to a plus. Keep the tool row
  at window scale along the bottom, visible only during drawing. The pen stays
  on for successive strokes. Shapes return to Select with their handles visible.
  Keep the permanent contrast edge of the ink legible across screenshot colors.
  Show selection with a tinted background and solid handles only in the editor.
- In normal use, drags on the grid pan. While drawing, gestures starting inside
  the fitted image belong to that image. Its clear margins, header and resize
  handle stay outside the picture. Store its marks in fractional coordinates,
  so moving, resizing and copying the image preserve the annotation positions.
  Free marks use board coordinates. Keep the original file and flatten the
  picture with its marks only for the explicit copy action.
- Reuse the same camera. Place new blocks away from Workflow, nearby boards
  and open reports. Reveal a new block with the smallest necessary movement
  so adding a note during a discussion preserves the surrounding context.
- Notes keep Markdown as their source. Return continues the list, preserves
  indentation and resets completed checkboxes. Keep existing manual breaks in
  numbering. An empty item ends the list. Shift-Return inserts a plain newline.
  Code fences and input composition suppress list commands. Apply each list
  edit through TextKit in one undo step.
- Undo belongs to the text field while typing. The board keeps a separate,
  bounded history per open tab. A complete gesture is one change. Keep ink
  optional in saved blocks and spaces so previous projects open unchanged.

## Node links · 2026-12-18

- Show the four connection dots only on the hovered project node, task or
  Tasks panel. Include each dot's full hit area in the hover region, even
  outside the card. Hide the dots on exit, including on selected nodes.
  Keep existing lines and an active drag independent of dot visibility.
- The panel stays available before the first task. A drop on the panel
  links the group, while a drop on a task addresses only that worker.
  Give the worker its own mark and Tasks a grid icon in the editor.
- Drag a dot to a card or select two dots with clicks, Space or Return.
  Save the chosen sides. A drop on a card body uses its nearest dot.
  Separate hit areas at the midpoint between neighbours even when zoomed
  out. A disabled Harness Link stays off. Trigger Creator can reply.
- A wire leaves each port perpendicular to the edge. Keep facing ports
  inside their shared channel. For a turn behind the source, leave room
  for a smooth bend clear of its corners. Reuse this route during a drag
  and for traffic so the preview, saved trace and messages line up.
- The dotted trace shows direction. Light fills it from the sender, or
  from both ends toward the middle. Give real traffic priority and use
  a still trace with Reduce Motion. Keep the line free of floating buttons.
- Click the line to edit. Starting a drag on it still pans the board.
  Highlight visible dots for hover, focus and selection. When navigating
  by keyboard away from the pointer, mark the focused side with a short
  bar without revealing the dots. Escape closes the
  editor. Delete requires an open link so initial focus cannot remove one.
  Each endpoint also offers the links and Disconnect in its context menu.
- Keep the editor at window scale in one 56 pt row. Put each mark before
  its name and three direction arrows between the names, followed by the
  trigger and unlink icons at every width. Show “Create Trigger” and
  “Remove Link” on hover and keyboard focus. Explain unavailable arrows on
  hover. Keep the endpoints in board order as direction changes. A change
  in direction never grants permissions. Keep Triggers beside Boards in
  the canvas menu. [M138, M169, R214]

## Canvas menu · 2026-12-18

The owner struck out the two loose rows at the upper right (the toolbar,
then Triggers and Boards) and drew one compact vertical menu instead.

- One entry at the right end of the header, 28 pt tall, styled like the
  project controls beside it. It shows three lines and, when trigger
  proposals or runs wait for the owner, their count. The header stays one
  row at every window width.
- The entry opens a native popover with one 240 pt column of 28 pt rows:
  Node, Tools & Skills, Done, Triggers, Boards; Actual Size,
  Center Canvas; Settings. Hairlines separate the four groups. Each row has
  an 18 pt icon column, its name and one right-aligned detail: a count, the
  zoom, a shortcut or Boards’ chevron. Triggers keep the Trigger Creator
  switch symbol; pending triggers sit on a quiet plate.
- Hover fills the whole row and press deepens it. A neutral fill marks the
  shelf panel that is open on the board. Keyboard focus adds a blue tint.
  Disabled rows dim and ignore the pointer. A chat or the
  changes window leaves only the view rows and Settings; with no project
  only those are shown. Hover 110 ms, press 90 ms, none with Reduce Motion.
- A row acts and closes the menu. Triggers and Settings replace it in the
  same place, so one surface is open at a time. Boards opens its own
  native menu from the row. Escape and a click outside close the popover;
  near a screen edge the system moves it. ⇧⌘0, ⌘0 and ⌘, work while the
  menu is closed.

## Workflow cards · 2026-12-18

- Use the agent surface and model controls for Review and Report. Drag the body to move it. Keep the four wire ports and task drops. Click the card or its role button to inspect the check. The role button can also be dragged to a worker.
- A Consilium starts with two models. Use Add model to grow the team, Make leader to swap roles and the minus button to remove a participant while at least two remain. Model changes invalidate prior verdicts without disconnecting tasks. Lock the pickers during a run.
- In Project node, keep Back in the header. Show attached skills and the prompt, with a link menu for available workers. Only linked workers need rows for actions and results. Size the panel to wrapped content and scroll once it reaches the window edge.
