# Design regression checks

The reference build for this audit is `3e99aad`. Its installed build marker
matched the source revision. The tests below used isolated fixtures and fake
agent responses. No live project was edited. This is a baseline for reviewing
[the current decisions](../DESIGN.md), including changes still to come.

## Node cards and tools

Run `make test-appearance`. Inspect the light and dark
`workflow-cards.png` and `workflow-dark.png` captures in the build directory.
Review and Report should match the agent header and have no launch arrow
in the corner. Keep the model selector, role action and drag behavior.
In `workflow-tools.png`, check the worker prompt and separate Tools and
Skills lists. A user-named Review node can still exist on the board.

Both themes showed the expected headers. The old launch arrow was already
removed in `27b1ef1`. The library showed Session Recall and a saved Design Review
skill. [SupportTests](SupportTests.swift) also decoded retired tool IDs and
verified that they cannot be dropped, toggled on or sent as active context.

The separate `--cards` interaction test failed on the base revision at
“Missing icon picker” in an offscreen window. This does not establish a
production defect. Keep its click and drag assertions in the full test suite.
The appearance check does not exercise gestures.

## Coverage by scenario

“Fixture” means the indicated assertions ran against isolated data. “Source”
means the path was inspected. Open checks still need an end-to-end pass.

| Scenario | Evidence | Open check |
|---|---|---|
| Context usage and reduction · M95 | Fixture from [HarnessTests](HarnessTests.swift). With 500,009 tokens used, a resumed Codex thread reduced to 300,000 gets a 270,000 compaction threshold. A fresh thread gets none. | Verify the ring and next actual compaction in a live conversation. |
| Working checklist · M171 | [ExplorerRunTests](ExplorerRunTests.swift) exercised plan creation, step progress and restoration. [WorkerPlan](../Sources/WorkerPlan.swift) handles hover. | Point at Working during a real run and check step transitions and edge spacing. |
| Per-task changes and motion · R246 | [TaskGitTests](TaskGitTests.swift) verified isolated diffs. [WorkerMotion](../Sources/WorkerMotion.swift) selects the state. | Compare two running cards, including Reduce Motion. |
| Cleanup after merge · M99 | [TaskGitTests](TaskGitTests.swift) exercised clean, dirty and stale worktrees with disposable repositories and simulated PR responses. | Verify cleanup against a real merged PR during release. |
| Routes · R239 | [BoardRouteTests](BoardRouteTests.swift) covered moving nodes, narrow rows, occupied ports and sender paths at multiple zoom levels. | Confirm moving obstructions on the live canvas. |
| Terminal · R210, L51 | [ShellRunTests](ShellRunTests.swift) exercised output, input, hidden values, stop and rerun. [Markdown](../Sources/Markdown.swift) gates Run on a runnable language and command context. | Exercise Run from a worker message. Inline text is not a runnable block. |
| Queue · L55, L32 | [BoardAgentTests](BoardAgentTests.swift) covered queue edits, files, cancellation and FIFO. [TaskChat](../Sources/TaskChat.swift) shows the edit pencil. | The older request about dismissing an answered attention card needs a current equivalent. |
| Worker settings · M176 | [ExplorerRunTests](ExplorerRunTests.swift) verified prompt, tool and skill isolation, persistence and delivery to a fake worker. | Confirm a connected worker can retrieve real project context. |
| Consilium · M121, M124, M125 | [ConsiliumTests](ConsiliumTests.swift) and [routing tests](ConsiliumRoutingTests.swift) covered two parallel reports, leader synthesis, requester continuation, stop and failure. | Check provider-specific behavior separately. |
| Handoff search · M153 | [SupportRun](../Sources/SupportRun.swift) can use saved Handoff notes in a follow-up. This does not establish search coverage. | Find the same accepted task by a distinctive phrase in whycode and global Session Recall. Both searches are unverified. |
| Backlog and attention · L91, L79, L45 | Legacy requests only. No current decision was established for a separate attention window. | Confirm applicability before adding any UI. |
| Moving the whole area · M98 | `make test-handoff` moved the review surface, folded and reopened it. [BoardTests](BoardTests.swift) also exercised moving a block with an anchored arrow. | Drag the complete editable group and check relative positions after reopening. |
| Conflict wording | [CanvasHandoff](../Sources/CanvasHandoff.swift) and the Handoff fixture preserve a conflicting revision under `Proposed ·`. | This wording is a proposal. Preserving both edits does not approve the label. |

The old L references describe the previous product. They are questions to
verify, not approval to add controls. The app-wide test suite and live release
were outside this audit.
