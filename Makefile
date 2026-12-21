APP := .build/whycode.app
SOURCES := $(wildcard Sources/*.swift)
WORKER_PLAN := Sources/WorkerPlan.swift
DESIGN_SKILL := Agents/Skills/design-review/SKILL.md
LINK_MODULES := whycode-explorer.mjs antigravity.mjs session-recall.mjs lib.mjs journal.mjs transports.mjs rpc.mjs
LINK_FILES := $(addprefix Agents/HarnessLink/,$(LINK_MODULES) LICENSE)
TARGET := $(shell uname -m)-apple-macosx15.0

.PHONY: build run

build: $(APP)/Contents/_CodeSignature/CodeResources

$(APP)/Contents/_CodeSignature/CodeResources: $(SOURCES) Agents/explorer.md Agents/similar-tasks.mjs $(DESIGN_SKILL) $(LINK_FILES) Sources/Grain.metal Info.plist Assets/whycode.icns $(wildcard Assets/marks/*.svg) Makefile
	plutil -lint Info.plist
	@# Recreate the bundle so incremental builds also adopt the new filename casing.
	rm -rf .build/whycode.app
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	xcrun swiftc -O -parse-as-library -target $(TARGET) $(SOURCES) -o $(APP)/Contents/MacOS/whycode
	xcrun -sdk macosx metal -c Sources/Grain.metal -o .build/Grain.air
	xcrun -sdk macosx metallib .build/Grain.air -o $(APP)/Contents/Resources/Grain.metallib
	cp Info.plist $(APP)/Contents/
	cp Assets/whycode.icns $(APP)/Contents/Resources/
	mkdir -p $(APP)/Contents/Resources/marks && cp Assets/marks/*.svg $(APP)/Contents/Resources/marks/
	mkdir -p $(APP)/Contents/Resources/Agents/HarnessLink
	cp Agents/explorer.md Agents/similar-tasks.mjs $(APP)/Contents/Resources/Agents/
	mkdir -p $(APP)/Contents/Resources/$(dir $(DESIGN_SKILL))
	cp $(DESIGN_SKILL) $(APP)/Contents/Resources/$(DESIGN_SKILL)
	cp $(LINK_FILES) $(APP)/Contents/Resources/Agents/HarnessLink/
	codesign --force --sign - $(APP)
	codesign --verify --strict $(APP)

.PHONY: sync-harness-link
sync-harness-link:
	@test -n "$(HARNESS_LINK)" && test -f "$(HARNESS_LINK)/LICENSE"
	@set -e; stage=$$(mktemp -d); trap 'rm -rf "$$stage"' EXIT; \
	  (cd "$(HARNESS_LINK)/plugins/claude-codex-link/scripts" && cp $(LINK_MODULES) "$$stage/"); \
	  cp "$(HARNESS_LINK)/LICENSE" "$$stage/"; \
	  sed -E "s/from: '[Ww]hy[Cc]ode'/from: 'whycode'/g" "$$stage/whycode-explorer.mjs" > "$$stage/normalized" && mv "$$stage/normalized" "$$stage/whycode-explorer.mjs"; \
	  (cd "$$stage" && git apply -p3 "$(CURDIR)/Agents/worker-plan.patch") || \
	    { echo "Harness Link changed. Refresh Agents/worker-plan.patch before syncing." >&2; exit 1; }; \
	  mkdir -p Agents/HarnessLink; cp "$$stage"/* Agents/HarnessLink/

run: build
	open $(APP)

BOARD_FLAGS ?= -j 4
BOARD_SOURCES := Sources/ProjectBoard.swift Sources/BuildNode.swift Sources/NodeWiresView.swift Sources/WirePulse.swift Sources/TriggerViews.swift Sources/BoardMenu.swift $(wildcard Sources/Canvas*.swift) Sources/BoardBlock.swift Sources/BoardInput.swift Sources/Harnesses.swift Sources/OpenRouter.swift Sources/ControlFeedback.swift Sources/ConnectionSettings.swift Sources/HarnessLimits.swift Sources/BoardLink.swift Sources/BoardRoute.swift Sources/Support.swift Sources/Skills.swift Sources/Workflow.swift Sources/NodeLinks.swift Sources/WireTriggers.swift Sources/BoardAgents.swift Sources/SimilarTasks.swift Sources/AgentBuilder.swift Sources/NodeViews.swift Sources/SupportRun.swift Sources/Consilium.swift Sources/SupportViews.swift Sources/GitDiff.swift Sources/OrchestratorCard.swift Sources/OrchestratorRun.swift Sources/CodexContext.swift Sources/TaskGit.swift Sources/AppBuild.swift Sources/LiveRuns.swift Sources/ExplorerCard.swift Sources/ExplorerRun.swift Sources/WorkerStartup.swift Sources/MockTasks.swift Sources/TaskCard.swift $(WORKER_PLAN) Sources/TaskChat.swift Sources/TaskFlow.swift Sources/WorkerMotion.swift Sources/MessageEditor.swift Sources/ChatFiles.swift Sources/Markdown.swift Sources/ShellRun.swift Sources/GrainWindow.swift Tests/TaskSamples.swift Tests/WireProbe.swift Tests/BoardTests.swift
BOARD_SOURCES += Tests/CanvasAuthoringTests.swift
# Reuse only the focused test executable. The integration gate below always compiles from scratch.
.PHONY: test-appearance test-inspector test-wires test-handoff test-done
test-appearance test-inspector test-wires test-handoff test-done:
	@python3 Tests/FocusedBoard.py $(@:test-%=%) -target $(TARGET) $(BOARD_FLAGS) -- $(BOARD_SOURCES)

.PHONY: test
test:
	mkdir -p .build
	node Tests/AgentModes.mjs
	python3 -B Tests/FocusedBoardTests.py
	xcrun swiftc -target $(TARGET) Sources/Projects.swift Tests/ProjectsTests.swift -o .build/ProjectsTests
	.build/ProjectsTests
	xcrun swiftc -target $(TARGET) $(BOARD_SOURCES) -o .build/BoardInteractionTests
	.build/BoardInteractionTests
	xcrun -sdk macosx metal -c Sources/Grain.metal -o .build/Grain.air
	xcrun swiftc -target $(TARGET) Sources/GrainWindow.swift Tests/GrainTests.swift -o .build/GrainTests
	.build/GrainTests
	xcrun swiftc -target $(TARGET) Sources/Harnesses.swift Sources/OpenRouter.swift Sources/ControlFeedback.swift Sources/ConnectionSettings.swift Sources/HarnessLimits.swift Sources/OrchestratorCard.swift Sources/OrchestratorRun.swift Sources/CodexContext.swift Sources/TaskGit.swift Sources/AppBuild.swift Sources/LiveRuns.swift Sources/ExplorerCard.swift Sources/ExplorerRun.swift Sources/WorkerStartup.swift Sources/GrainWindow.swift Sources/TaskCard.swift $(WORKER_PLAN) Sources/TaskChat.swift Sources/TaskFlow.swift Sources/WorkerMotion.swift Sources/MessageEditor.swift Sources/ChatFiles.swift Sources/Markdown.swift Sources/ShellRun.swift Sources/BoardLink.swift Sources/BoardRoute.swift Sources/Support.swift Sources/Skills.swift Sources/Workflow.swift Sources/NodeLinks.swift Sources/WireTriggers.swift Sources/BoardAgents.swift Sources/SimilarTasks.swift Sources/AgentBuilder.swift Sources/NodeViews.swift Sources/SupportRun.swift Sources/Consilium.swift Sources/SupportViews.swift Sources/GitDiff.swift Sources/MockTasks.swift Tests/TaskSamples.swift Tests/BoardRouteTests.swift Tests/TaskCardTests.swift -o .build/TaskCardTests
	.build/TaskCardTests
	xcrun swiftc -target $(TARGET) Sources/ShellRun.swift Tests/ShellRunTests.swift -o .build/ShellRunTests
	.build/ShellRunTests
	xcrun swiftc -target $(TARGET) Sources/Harnesses.swift Sources/OpenRouter.swift Sources/ControlFeedback.swift Sources/ConnectionSettings.swift Sources/HarnessLimits.swift Sources/BoardLink.swift Sources/BoardRoute.swift Sources/Support.swift Sources/Skills.swift Sources/Workflow.swift Sources/NodeLinks.swift Sources/WireTriggers.swift Sources/BoardAgents.swift Sources/SimilarTasks.swift Sources/AgentBuilder.swift Sources/NodeViews.swift Sources/SupportRun.swift Sources/Consilium.swift Sources/SupportViews.swift Sources/GitDiff.swift Sources/OrchestratorCard.swift Sources/OrchestratorRun.swift Sources/CodexContext.swift Sources/TaskGit.swift Sources/AppBuild.swift Sources/LiveRuns.swift Sources/ExplorerCard.swift Sources/ExplorerRun.swift Sources/WorkerStartup.swift Sources/GrainWindow.swift Sources/TaskCard.swift $(WORKER_PLAN) Sources/TaskChat.swift Sources/TaskFlow.swift Sources/WorkerMotion.swift Sources/MessageEditor.swift Sources/ChatFiles.swift Sources/Markdown.swift Sources/ShellRun.swift Sources/MockTasks.swift Sources/Repository.swift Tests/TaskSamples.swift Tests/ExplorerRunTests.swift Tests/SupportTests.swift Tests/ConsiliumTests.swift Tests/ConsiliumRoutingTests.swift Tests/RouterTests.swift Tests/BoardAgentTests.swift Tests/WireTriggerTests.swift Tests/TaskGitTests.swift Tests/HarnessTests.swift -o .build/HarnessTests
	.build/HarnessTests

.PHONY: markdown-preview
# Shows how the task chat renders a Markdown answer: make markdown-preview FILE=a.md OUT=a.png [SURFACE=light]
markdown-preview:
	mkdir -p .build
	xcrun swiftc -O -target $(TARGET) Sources/Harnesses.swift Sources/OpenRouter.swift Sources/ControlFeedback.swift Sources/ConnectionSettings.swift Sources/HarnessLimits.swift Sources/OrchestratorCard.swift Sources/OrchestratorRun.swift Sources/CodexContext.swift Sources/TaskGit.swift Sources/AppBuild.swift Sources/LiveRuns.swift Sources/ExplorerCard.swift Sources/ExplorerRun.swift Sources/WorkerStartup.swift Sources/GrainWindow.swift Sources/TaskCard.swift $(WORKER_PLAN) Sources/TaskChat.swift Sources/TaskFlow.swift Sources/WorkerMotion.swift Sources/MessageEditor.swift Sources/ChatFiles.swift Sources/Markdown.swift Sources/ShellRun.swift Sources/BoardLink.swift Sources/BoardRoute.swift Sources/Support.swift Sources/Skills.swift Sources/Workflow.swift Sources/NodeLinks.swift Sources/WireTriggers.swift Sources/BoardAgents.swift Sources/SimilarTasks.swift Sources/AgentBuilder.swift Sources/NodeViews.swift Sources/SupportRun.swift Sources/Consilium.swift Sources/SupportViews.swift Sources/GitDiff.swift Sources/MockTasks.swift Tests/MarkdownPreview.swift -o .build/MarkdownPreview
	.build/MarkdownPreview $(FILE) $(OUT) $(SURFACE)
