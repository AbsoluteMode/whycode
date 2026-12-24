# whycode

> I’m in a bit of a creative rut with whycode right now.

whycode is a native macOS app for coordinating coding agents on a shared
project board. Assign tasks to Codex, Claude Code or Antigravity, inspect
changes in separate Git worktrees and review pull requests on the board.

## Build and run

Use macOS 15 or later and Xcode with the Metal toolchain installed.

```sh
git clone https://github.com/AbsoluteMode/whycode.git
cd whycode
make run
```

This builds and opens `.build/whycode.app`. Use `make build` to build
without launching. The local build uses `com.rootwise.whycode.next`.

To run agents, configure a supported CLI in **Settings → Harnesses**.
For GitHub tasks, install Git and sign in to the GitHub CLI (`gh`).
Use trusted projects. Writable agents can run commands with your macOS
account’s permissions. See [task permissions](#task-permissions) for details.

## Projects

Click **Add Project** or press **⌘O** to select a folder. The system picker
also lets you create a folder. Each new folder opens in a tab on the right.
Use **+** to add another. Reopening a folder selects its existing tab.

Click a tab or use **⌘⇧[** and **⌘⇧]** to switch. **×** closes only that tab.
whycode remembers the open tabs and the last selection in its own macOS
preferences. These preferences stay outside the selected folders.

## Project board

Drag empty space, swipe with two fingers, or use the mouse wheel to pan.
A new project opens with an empty **Tasks** block inside **Workflow**. Click
**New task** there to start a task. Open **Node** to edit the Worker role or create an agent. Drag agents and Tasks independently.
Arrow keys move a focused block by eight points. Agent positions are saved
per project. Press **⌘0** to center on the selected agent or the first node.

Choose **Boards** to open an example above Workflow, create a blank board,
jump back to Workflow or show the whole canvas. Add a Markdown note or an
image from a board header. Double-click a note to edit it. Drag a title to
move the board or block, drag the lower-right arrow to resize a block and
click the chevron to fold it. The **…** menu renames or removes an item.
**Boards → Restore Last Removed** brings it back while the project stays open.
Boards and imported images are saved per project in Application Support.

### Notes and drawing

Double-click a note or choose **Edit**. Type `1. First` and press **Return**
for `2. `. Bullets (`-`, `+`, `*`), quotes and checklists continue too.
The next checkbox starts unchecked. Press **Return** on an empty item to
finish, **Shift-Return** for a plain newline, or **Tab** and **Shift-Tab**
to indent and outdent a list item. Backspace just after a marker removes it.
**Esc** or **⌘Return** ends editing. In reading mode, click a checkbox or
use **Tab** and **Space**.

With text editing closed, paste a screenshot with **⌘V** or drop an image
file on a board. If there are no boards yet, the picture starts a new one.
The pencil in a board header starts drawing. Double-clicking an image also
opens the drawing tools. Drag on the picture to annotate it, or in free
space to sketch on the board. The pen stays active for multiple strokes.
A rectangle, oval or arrow switches back to **Select** after drawing.

With **Select**, drag the stroke to move it, drag either handle to reshape
a figure or arrow, or pick a color to recolor it. Press **Delete** to remove
the selection and **Esc** to leave drawing. **⌘Z** and **⇧⌘Z** undo and redo
board changes while the project tab is open. During typing they edit text.
Choose **… → Copy with Markup** on an image to put a PNG on the clipboard.
The original stays intact. The picture and its marks move and resize together.

### Worker

Open **Node → Worker** to edit the prompt for this project. **Save** applies it
to the next turn of every task, including assignments from the orchestrator.
An individual task can have its own additional instructions. **Restore default**
restores the original role text in the editor. Save to apply it.

### Build an agent

Choose **Node → New Node**, then **Single** or **Consilium**. You can also start from an editable preset.

| Preset | Skills and context | Worktree | Harness Link | Create task |
| --- | --- | --- | --- | --- |
| New Node · Single | None | Read only | Off | Off |
| Orchestrator | Orchestrator | Read only | Send & reply | On |
| Explorer | Session Recall | Read only | Reply only | Off |
| Service Node | Nodes, trigger proposals and skills | Read only | Reply only | Off |

Choose the harness, billing route, model and reasoning level. Review the
permissions and click **Create node** or **Create agent**. Use **Prompt** to add your own guidance.
Click the speech bubble at the bottom right of a card to open its chat in
the middle of the canvas. Click its icon at the top left for settings.
Renaming a node or changing a skill never changes its permissions.

For an **Orchestrator**, write the decision rules in **Prompt**. You can specify
when to ask a question, which worker should receive related requests and when
to create a task. whycode supplies the available commands, their formats and
permissions. A link from Tasks to Explorer gives workers access to Explorer.
The Orchestrator sees Explorer only through its own outgoing link.

Before dispatch, whycode looks up similar tasks in local Session Recall. Simple
greetings and common status questions skip this lookup. Up to 15 matches appear,
with linked workers first and completed tasks as read-only references. The Orchestrator can also see
its own pending assignments. A failed search leaves the linked roster available.
After one read-only question, the Orchestrator can still send work to a linked worker.

When the Orchestrator creates a task or sends a follow-up, both chats show the
same short request under **To worker**. Expand **Original messages** to see
the selected messages in order, with their files. The Orchestrator can select
individual attachments and skip unrelated topics. whycode includes the latest
owner text even if the Orchestrator selected only earlier messages. In that case
it includes a single file automatically and leaves multiple files to explicit selection. Any comment
appears separately.

For a worker with an open PR, the Orchestrator chooses a follow-up mode.
**Interrupt** stops the pending merge so the worker can revise the same PR.
If you already chose **Merge & Build**, whycode resumes after the last correction
and fresh checks. Before acceptance, you receive the revised Handoff.
**Queue** starts the next task from the merged branch after GitHub confirms the
current PR. Each queued task gets its own worktree. A merge already submitted to
GitHub must settle before the worker can edit again. If a queued task finishes
without changes, **Finish** releases the next request after checking the worktree.

### Service Node

Choose **Node → Service Node**. The first time, choose a model and click
**Create node**. The same chat opens each time. For example, ask “Create a
Review node named Coverage that checks for missing tests.” The new card
appears on the canvas without starting a run or connecting any links.
Specify a model and reasoning level or use the chat’s current model.
You can create an agent, Explorer, Orchestrator, Review, Report or Consilium.
Only the owner can create nodes or work with skills. Linked senders can
request trigger proposals.

Older workflows combine Trigger Creator and Skill Builder chats in board
order. The first Trigger Creator keeps its model and position when both
exist. To use an earlier configuration, right-click the card, choose
**Edit service node**, then open **Previous models** in the model picker.
Use the tray in chat to switch between recovered drafts. Links and pending
proposals follow the combined node.

### Links and triggers

Drag from a dot on any side of a card to another card, or select two dots.
Click a link to choose its direction. **→** lets the sender ask and receive the
reply. **↔** lets either end initiate a request. To disconnect, select the
line and press **Delete** or use the dot’s context menu.

A link to **Tasks** covers every current and future worker on this board.
A link to one worker takes precedence over that group link in both directions.
For Review or Report, drag from either end to connect **Tasks → check**,
even on an empty board. Each task gets its own result. You can also link
individual tasks. Removing the panel link keeps those individual links and results.

Reviews with the **Design Review** skill have the **Before Handoff** tag.
By default they check visible changes. An explicit trigger controls scope and can pause the check.
whycode waits for publication and the verdict. If revisions are needed, it sends the
findings to the same worker for one correction before showing the result. This requires
edit access and an available worker on the original subscription model. Paid checks still
require confirmation. whycode never starts a paid correction automatically.
Design feedback stays out of the acceptance controls and does not prevent merging.
Reopening the project does not start checks or corrections on existing Handoffs.
A worker finishing during a whycode update delivers its new UI result to the
replacement app for the same check.

Each agent sees only the contacts it can reach on this board. **Off**
excludes a node from peer messaging. **Reply only** lets it answer a
request. **Send & reply** also lets it initiate a request. Owner messages
work in all three modes. A peer request runs read-only and cannot initiate
a second request or create a task. An API recipient requires explicit
confirmation. After an ordinary chat request, the sender continues once
on its selected model. With OpenRouter this continuation is a separate
paid call. The board does not address external terminal sessions.

Ask **Service Node** to propose a trigger. The owner approves each
proposal in **Triggers** before it can run.

- **New link.** Connect Orchestrator to Service Node. Ask Orchestrator,
  “Ask Service Node to link me with Explorer so it checks my answers.”
  Review the direction and assignment in **Triggers** and click **Connect
  & attach**. A sender can propose only its own outgoing link. Name the
  intended recipient explicitly if there is no link yet.
- **Existing link.** Select the link and click **Create Trigger**. Use
  **Ask Service Node** to start a draft for this direction or **Add Service
  Node** to configure one first. Describe the assignment, send the request
  and confirm with **Approve & attach** in **Triggers**.
- **Reusable rule.** In the Service Node chat, ask “When a task prepares a
  Handoff, send it to Review to check test coverage.” Click **Add to library**
  in **Triggers**. On a compatible link, select **Create Trigger → Attach**.
  **Disable** pauses one binding. **Detach** removes it. Removing a direction
  clears its binding and keeps the library entry.

A new Handoff can start a linked Review or Report with the assignment and
Handoff summary. On a Tasks link, each task has its own API confirmation.
An individual trigger for that check takes precedence, even when paused.
Between agents, a new answer to you can send the assignment
and up to 3,000 characters of that answer. Both chats show the reply.
Trigger replies cannot start another trigger. Each direction accepts one
rule. A new event runs at most once per binding. Reopening the project
never replays saved events. Check **Triggers** for the last outcome or a
skipped request. API requests wait for **Send · API** in the board or
**Run · API** in Triggers for a check.

A worker can ask a linked Explorer for missing evidence and continue with
its existing worktree permissions. The Antigravity adapter uses the bundled
Harness Link runtime. Codex and Claude Code use the local task runners.

Click empty canvas space and enter a question. **Return** starts a live board. **Shift-Return** adds a line. **Esc** hides the draft.
Drop or paste files into the question. Images in the first message go onto
the board. Other files and follow-up attachments stay with the chat turn.
Click a thumbnail in chat to open the preview. Paid models wait for **Send · API**.
The question opens near the click, clear of Workflow and other boards.
Each discussion has a writable canvas with the question, answer and input
on its right. Click anywhere blank inside the dotted boundary to write.
Press Escape to finish. Drag a heading or the grip on the left of your text
to move it. Use the chevron to read the rest of a long section.

The toolbar in the title adds text, drawings, files and animations. Drop
files onto the canvas or use **Attach → Paste link** to pin a web address.
Select a file before asking a question about its contents. Web links open
only when clicked. Drag the title to move the board or
any edge or corner to resize it. Click **+** beside a question to copy its
private answer into a note.

Choose a model below the input. The menu shows full model names. Hover over
the Gemini name to see its reasoning level. The choice applies to future questions
on this board only. A progress ring in the title shows when the agent is working.
Click the square in place of Send to stop the reply.

Swipe up on the question for the previous exchange and down for the next one.
With a keyboard, focus the question and use the up and down arrows. Scroll over
a short summary or focus it and press Down to read the full formatted reply in
place. Long replies scroll independently.

Ask a question in your own words. Short answers can stay in chat. The board
can hold a written explanation, steps, a comparison table, a diagram or
examples you can switch between. Double-click to edit the Markdown. Select
a step, row or example to ask a follow-up about that part. Use Undo to
restore the previous board without losing the conversation.

Open an image to see the marked area, a recording to play from the relevant
moment or a PDF to read the cited page. References use local project files
and files you attach to this conversation. A written guide can also open as a
PDF. Save it or copy the Markdown from the preview.

Use **Add animation** for a playable example. Double-click the scene to
edit its Markdown table. Each row describes a frame. The first column holds
the caption and the remaining columns give each object's location. Reuse
location names across frames and enter an em dash to hide an object.
Play, pause or step through the sequence. Select a frame to discuss it.

Click a block, Shift-click more, or drag a selection across blocks. **Ask** focuses
the message field. **Arrow** lets you point at a specific spot. Double-click note
text to edit it. Right-click the board title to add a note or an image.

Drag the title onto a task, a new task slot or a node. Add an optional request and
send. The paperclip on the recipient switches between **As sent** and **Live**.
The board chat and drafts stay private. A worker can update the live board during
its task. If you edit a note while the worker is answering, your text wins.

## Tasks

Each card in **Tasks** shows a task over a field of dots with its
title, agent, activity and current diff or pull request.

Click the task title to open a chat window from the card to the middle of the board, with the
task's chat in it: the latest answer, a field to reply (**Return** sends), and a rail with a
short line for each request. Scroll to read back through the conversation:
there is no scroll bar, the line of the exchange in view is the long one.
Click a line to jump to its exchange. Code blocks have **Copy** (which then offers **Terminal**) and, for shell
commands, **Run** with output and input right in the chat. whycode finds the agent programs on this Mac (Codex, Claude
Code, Antigravity) and offers the models, reasoning levels and speed tiers
each one reports, and keeps them fresh on its own. Where a harness reports a
context window (Codex), hover over the ring for the latest token count and
the selected window. **Last** marks a previous request without a live thread.
A dash means no reading yet. When a continued worker thread fills the selected
window, **Compact on send** appears. Codex compresses history on the next send.
Moving the slider alone makes no request. A click on the
harness opens a picker with each harness's logo, name and weekly limit.
The top-right menu
groups **Node**, **Tools & Skills**, **Done**, **Triggers**, **Boards**, zoom, **Center Canvas**
and **Settings** (⌘,). Settings controls the default models across projects. The dashed slot after
the last task makes a new, untitled task and opens its chat.
Pinch or hold **⌘** and scroll to zoom the board (**⌘−**, **⌘=**).
Choose **Actual Size** in the menu or press **⇧⌘0** to return to 100%.
Attach files with the paperclip, a drop or **⌘V**;
they show as previews, and a click opens, plays or previews them. Answers are shown as formatted Markdown;
`make markdown-preview FILE=a.md OUT=a.png` renders any file the same way. Click anywhere past the window, its
close button, or press **Esc** to leave. A reply you typed and did not send
stays with the task, and a scribble appears by its title until you
send or clear it. Use the copy button beside a request or answer to copy all its text,
including Markdown. Select text for a shorter excerpt.

### Task permissions

New task workers can edit by default. Opening a chat never changes worktree access.
For writable workers in a verified task worktree, whycode runs Codex and Antigravity
without a terminal sandbox. The worktree separates Git changes. Commands can access
other files and services available to your macOS account. Claude Code (subscription
and API) has Edit and Write for the project and no shell tool.
Each new coding task starts from the default branch of the project's GitHub origin in a separate
Git worktree under `~/.codex/worktrees`. Uncommitted changes in the open project stay there.
Workers can edit concurrently. **Task diff** compares one worktree with its starting commit.
Use Git and an authenticated GitHub CLI (`gh`) with permission to push and create pull requests.
At Handoff, whycode commits non-ignored changes in the task worktree and pushes a draft PR.
Keep private files and generated output outside version control. Revisions update that PR.
Tasks created by the orchestrator start immediately with the default model, including paid API models.
**Start** remains available for unstarted requests from an earlier session.

The worker implements the change, reviews its diff, fixes issues and returns a Handoff.
For visible changes in a verified task checkout, the worker captures the changed interface
using a focused local preview with sample data. If capture is unavailable, the worker explains
why. This requires no full build or system test. Read-only and conflict turns use existing files.
Click the glowing question mark to answer in the same task. Open the envelope to see the worker's
**Handoff** beside Workflow. Read the problem and result on the left. On the right,
swipe horizontally over a screenshot, drag it or use the arrows to see each captioned
image in sequence. With pictures, observations appear under the result. Without pictures,
they appear on the right. Click a file by name to preview a document or play media.
Click the review status to read the full assessment. The same summary opens in **Done**.

Use **Edit board** in the title bar to work on the original blocks and annotations.
**Summary** returns to the compact view. Drag a picture or a block title to move it. Resize a block
from the bottom right. Select **Text** and click a picture to add a caption, or click
empty space to start a separate note. Select **Arrow** and drag between a note and a
picture to connect them. Choose **Draw** in the board menu to reopen the tools. Use ⌘Z to undo.

The wire from the task ends at its editable Handoff board. Open the envelope again
to return to the same board. On a whycode PR, send feedback to the worker,
open **Diff** or choose **Merge & Build**.
Each task has one editable Handoff. The worker updates the current result across
requests, including work you haven't opened yet. A follow-up can add a result
or rewrite an earlier one. Edits to the result are included in the next request.
Queued work waits for the current Handoff check. Earlier versions and annotations
remain available in Done. Personal notes and annotations stay on the board.
**Ask agent** receives the result sections and conversation history.

The worker can group notes and screenshots into rows or position them freely.
Use **… → Arrange Blocks** to align an existing board and **⌘Z** to undo.
Expand folded blocks first. Boards with unattached drawings keep their layout
so those marks stay in place. Zoom in to inspect an image.
The board keeps PNG and JPEG screenshots, UTF-8 evidence (TXT, MD, LOG, CSV, TSV, JSON,
JSONL, DIFF and PATCH), unencrypted PDFs, WAV, MP3, M4A, MOV and MP4 files through **Done**.
Each file must be a regular file under the task folder, up to 16 MiB. Screenshots may contain
up to 40 million pixels. Links, unsupported types and files flagged as sensitive are unavailable.
Each regular writable worker turn in a verified checkout gets a private Git-ignored output folder.
Save only the finished material directly in it. whycode keeps the declared artifact order
and picks up to 24 supported files from this turn's folder, skipping duplicates.
Earlier screenshots retained on the board are labeled as previous versions.
Open an accepted board in **Done** and use **Ask agent** for a follow-up.

The board shows actions based on the task and its links. You choose what happens next.

- Outside the whycode build queue, **Review** runs a linked Review node. API calls are labeled.
  Each required Review must approve the current conversation before completion.
- Type feedback directly into the message field. The task chat shares the same draft and attachments.
  Return inserts a line. **Send to worker** submits the message to this task's worker.
- **Merge PR** merges the checked commit. whycode closes the task and removes the clean worktree
  after GitHub confirms the merge. Conflicts, a changed commit or failed checks leave it open.
  The Done record links to the PR.
- **Finish** completes research without a PR. For a writable task, whycode verifies the original
  commit and clean worktree again before closing. Done links to the retained folder when it contains
  ignored files or the handoff references artifacts.

Older handoffs without a worktree still use **Accept**. A malformed response keeps the task open.
**Prepare Handoff** fills the reply field without sending a second request.

For a whycode PR targeting `main`, choose **Merge & Build** in Handoff. This approves
the task and moves the view to **Build**, a local service with no model or chat.
Open **Handoffs** on the node to review pending tasks individually. A suggestion alone
cannot start a merge. Changes merged outside the app do not trigger a build.

Click **Merge & Build** on more tasks to queue them in order. Handoff returns to
its task as soon as the queue accepts it. The checkmark reopens the same report.
Build shows the number
waiting. Each waiting task shows its position. Only one whycode PR can merge at a
time across project tabs. On its turn, whycode checks the approved Handoff, commit
and reviews again. A changed or failed task stays open and the next task proceeds.
Closing a tab cancels its waiting requests. Restarting never replays merge approvals.

When GitHub reports a conflict, whycode fetches the current `main` and confirms its
revision with the remote. If the branch moves during that fetch, whycode retries once
before starting the original worker. The worker resolves the conflict, reviews the diff against
both sides and records the reviewed file hashes.
Publishing and automatic merge require the same verified revision of `main` and a fresh
approval from each required review. If preparation fails, the Handoff stays available.

The task keeps its turn through conflict resolution, automatic checks and the final merge.
For an interrupted merge, **Merge & Build** verifies the saved edits and continues
in the same queue. If a verified resolution has later changes outside the conflicts,
the worker must check those changes separately. whycode compares every reviewed
file before committing. If a newer main adds conflicts, the worker resolves those too.
After a push, GitHub may briefly show the previous commit. whycode checks the
remote branch and waits up to a minute for the same open PR to catch up.
If the old commit still appears, choose **Merge & Build** again. whycode
verifies an already published commit without pushing it again.
If GitHub has not confirmed a submitted merge, retrying checks the outcome without
sending another merge. An interrupted local commit can resume after whycode
verifies the saved parent, index and file hashes again.
**Diff** compares the local result with the version of main being merged.
Once the queue drains, Build uses a clean snapshot of main containing the merged commits.
It verifies the signature and relaunches `/Applications/whycode.app`. The replacement shows
the installed revision. If the build fails, open **Details**, then **Retry build** to repeat
the build without merging again. The current app stays open.

During an update, the outgoing process keeps its running harnesses and sends progress and final
results to the new window. The new window can stop a run or answer an API confirmation.
An update never resends the task. This handover applies to app updates, not a force quit.

In chat, **Return** sends and **Shift-Return** inserts a new line. The field grows
to seven lines, then scrolls separately. In **Prompt**, both keys insert a newline.
Expand the editor with the diagonal arrows. **Done** returns to the node draft.

The app keeps each board, task chats, drafts and latest checks in workflow.json
inside the project's whycode journal under Application Support. Switching tabs
keeps workers running. After quitting and reopening whycode, task cards reconnect
to running Codex and Claude Code workers, including in background tabs. If the
worker finished while whycode was closed, the card picks up its answer. The
request is never sent twice. **Stop** and closing a project tab cancel its work.
Queued requests, pending approvals and merge conflict resolution do not resume.
If the worker journal is missing or no longer matches, check the task diff before retrying.

### Existing Review and Report nodes

Older boards keep their saved assessments and links. Click an existing node
on the canvas to open **Project node**. Change the model, its supported
reasoning, context and speed settings, or the skill here. Settings save
immediately. A changed model or parameter invalidates the previous verdicts
and keeps the links. These roles are absent from the **Node** menu.

Use **Handoff** for results. Right-click the check icon on a worker for
**Run** or **Stop**, including before Handoff. Running a check requests
a read-only assessment. This shares the task title
and its Handoff with the selected model. Older tasks share excerpts from the latest four exchanges.
In Handoff, Review requires a verdict and evidence, plus fixes when requesting changes.
Report requires findings and evidence. Checks run on request or through an enabled Handoff trigger.
The worker’s check menu can return findings to its draft for review.
Reviews other than Design Review must approve the current conversation before **Move to Done**.
A Report has no approval requirement. Changes made outside this conversation
require a manual rerun. The node stays available for other tasks.

### Consilium

Choose **Node → New Node → Consilium** and name the node. Choose two different models, then use **Add model** for each additional participant. Each model keeps its own reasoning level and billing route. Select **Make leader** to swap a participant with the current leader. Remove participants with the minus button until two remain. Switch to **Single** and save to keep only the leader.

Choose **Save preset**, enter a name and click **Save** to keep all models, their reasoning levels, the leader, prompt and selected skills in this project. Finish with **Create node** or **Save**. On another Consilium, use **Choose preset**. The preset copies settings without copying conversations, connections or permissions. Editing its settings on a node removes that node’s preset label and leaves the saved preset unchanged.

Linked senders see the active preset name beside the node name in their contact list. They address the node by ID. Only the owner can select a different preset.

Connect the caller to the node. Ask the node directly or ask a linked worker or orchestrator to consult it. All participants investigate independently. The leader compares their reports, resolves disagreements where possible and returns one conclusion. The calling worker waits, then resumes automatically. All reports stay with the node. Review and Report also expose them in Handoff. A paid consultation lists its API calls before starting. The leader runs twice.

For Git projects the participants receive separate disposable snapshots of the caller’s working files, including uncommitted changes. Snapshots omit Git metadata, ignored files, links, certain credentials and oversized files. Tests depend on the selected harness and the available files. Outside Git participants receive the brief and safe attachments only. Previous task histories remain readable in Done.

The agent chat shows the current stage and elapsed time above the composer. It names the linked recipient during a request. Explicit public Codex updates can appear here without becoming part of the task history.

### Tools & skills

To create or edit a skill in chat, choose **Node → Service Node**. New service nodes start with GPT-6.3-Astra. The model receives skill names and, for edits, the selected skill’s instructions. Choose **Review skill** to inspect the draft, then **Save** to update the library. Unsaved skill drafts last only for the current board session.

Open **Tools & skills** and choose an agent, task, Review or Report in **Add to**. Click a row to toggle it or drag it onto a card. Session Recall shares filtered project excerpts with the selected models. Retired tools and skills remain in saved boards and consultation history without adding file lists or instructions to requests. To inspect changes, open the diff on the task card.

**Add skill** opens an editor. Enter a name and instructions, or use **Import SKILL.md…** to review and save a local Markdown file (UTF-8, up to 64 KB). Only the instructions are copied. The source file, scripts and referenced files stay separate. Use the pencil to edit a skill or delete it with confirmation.

whycode starts a new library with **Design Review**. Skills live in `~/Library/Application Support/whycode/skills.json` across projects on this Mac. Saving a skill leaves it unattached. Once attached, its text goes to the selected model on future requests. Editing a shared skill affects every board using it. A skill grants no extra permissions and creates no workflow links.

### Session Recall and Antigravity

Install Node.js 22+ on your login shell's PATH. History search needs
`~/.local/bin/session-recall-mcp`. Enable Session Recall on an agent to
share filtered excerpts from this project with its model. Antigravity
requires a signed-in `agy` installation. Without a configured agent,
no default Explorer is contacted.

The app bundles the Harness Link runtime and license from
`Agents/HarnessLink`. To refresh them from a local checkout, run
`make sync-harness-link HARNESS_LINK=/path/to/claude-codex-link` before
building.

The grain is drawn by a Metal shader (`Sources/Grain.metal`), compiled by
`make build`; this needs Xcode's Metal toolchain.

### Harness connections

Use **Settings → Harnesses** to check local CLI connections. Codex and
Antigravity use their local sign-ins. For Claude Code, choose **Subscription**
or **OpenRouter API**. Enter an OpenRouter inference key and click **Connect**.
whycode checks the key and available Claude models before storing the key in
macOS Keychain. Use the pencil to replace or remove it. Switching to
Subscription leaves the saved key available for later.

In **New task**, open the model picker before sending the first request. On
an existing worker, click the harness name. For an agent, open its sliders. Choose
**Subscription** for a local sign-in or **API** for Claude Code through
OpenRouter. Each selection is local to that agent. Changing the default in
Settings leaves explicit selections intact. An unavailable route blocks
the request until you reconnect or choose another model.

The API picker shows the smaller of the account balance and the key's remaining
cap. If the key cannot read account credits, the picker labels the key limit
separately. Checking the connection calls no model. Sending an orchestrator
or task message with Claude API selected uses OpenRouter credits. Task workers receive the original brief and excerpts from up to four preceding exchanges, including when a new CLI session starts.

Run `make test` to check project selection, persistence, board navigation, the task light and the task card on macOS.
See [DESIGN.md](DESIGN.md) for the window controls.

## Theme, patterns and restarts

- The board follows the system light or dark appearance; node cards are always the opposite of the board.
- Each worker and agent has a distinct mark to the left of its title. Once all 100 rosettes are in use, new agents get numbered badges.
- During an incoming request the receiving card shows the sender’s mark and task name. Review and Report show active worker marks together. Replying or cancelling clears the indicator.
- Agent settings, drafts and replies survive a restart. Closing a project stops active requests. No agent starts on load.

## License

whycode is available under the [Apache License 2.0](LICENSE).
The bundled [Harness Link runtime](Agents/HarnessLink/LICENSE) uses the MIT License.
