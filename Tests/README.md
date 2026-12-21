# Local checks

Use a macOS GUI session with Xcode, Python 3 and Node.js. These checks use
temporary projects, private preferences and simulated agent replies.

| Command | Scope | Optional screenshots in `.build/` |
| --- | --- | --- |
| `make test-wires` | Routing, unlink by mouse, Tab order and Space, disabled state, 320 pt light and dark editor | `whycode_link_png=1 make test-wires` |
| `make test-handoff` | Board import, artifacts, review layout and feedback | `whycode_review_png=1 make test-handoff` |
| `make test-done` | Accepted canvas, replies, archive and API confirmation | `whycode_review_png=1 make test-done` |

The wire probe walks AppKit's key views and sends Tab, Shift-Tab and Space
to its own window. It checks rapid pointer passes and repeated popover use
in both themes. With captures enabled, each `Wire frame` line gives the
theme, elapsed milliseconds in that theme and the state in
`.build/unlink-<theme>-<state>.png`. No system input or accessibility
permissions are needed.

Focused checks share `.build/focused/BoardInteractionTests` within one checkout.
Each invocation prints build or validation time separately from scenario time.
Use `BOARD_FLAGS` for additional Swift flags (default `-j 4`). The compiler,
SDK, command line, inputs and executable must match for reuse. Run **`make test`**
before integration. It always recompiles and runs the full suites.

## Worker measurements

To monitor timings for an already running instance, use

```sh
log stream --level info --predicate 'subsystem == "com.rootwise.whycode.next" AND category == "latency"'
```

Group records by random run ID. Times use milliseconds on a monotonic clock.
Queue, launch, first reply, first completed file edit, first checking status
and worker completion are offsets from submission. Only streaming harnesses
with the corresponding events can report edit or checking offsets.
Worktree preparation, Explorer lookup or reuse validation and PR publication
are individual durations. Orchestrator lookups, merges and release attempts
have their own IDs. Release measures staging through the activation call.
The records contain no prompts, paths or model output.

The orchestrator may request a file map with `@brief TITLE | REQUEST` through
the ordinary addressed Explorer command. Creating that exact task in the same
turn can reuse the result for up to 120 seconds. Both links, Explorer settings,
a shared Git directory, matching HEAD and clean tracked and non-ignored
untracked files are required. Attached files and paid Explorer routes are
excluded. Explicit questions always use the normal routing and consent flow.
