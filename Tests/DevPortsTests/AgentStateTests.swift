import XCTest
@testable import DevPorts

final class AgentReconcileTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func session(_ state: AgentState, agent: AgentKind = .claude, message: String? = nil) -> AgentSession {
        AgentSession(agent: agent, sessionId: "s", cwd: "/tmp", state: state, message: message, pid: 42,
                     hostApp: nil, termProgram: nil, itermSession: nil, tmuxPane: nil,
                     stateSince: t0, turnStartedAt: nil, updatedAt: t0)
    }

    private func claude(_ status: String, at offset: TimeInterval, waitingFor: String? = nil) -> AgentReconcile.ClaudeStatus {
        .init(status: status, waitingFor: waitingFor, updatedAt: t0.addingTimeInterval(offset))
    }

    private func correct(_ s: AgentSession, now: TimeInterval, claude: AgentReconcile.ClaudeStatus? = nil,
                         child: TimeInterval? = nil) -> AgentSession? {
        AgentReconcile.correct(s, now: t0.addingTimeInterval(now), claude: claude,
                               newestCommand: child.map { t0.addingTimeInterval($0) })
    }

    // Claude

    func testApprovedPromptBecomesWorking() {
        let fixed = correct(session(.needsInput, message: "Wants to run: make"), now: 5, claude: claude("busy", at: 3))
        XCTAssertEqual(fixed?.state, .working)
        XCTAssertNil(fixed?.message)
        XCTAssertEqual(fixed?.stateSince, t0.addingTimeInterval(3))
    }

    func testRejectedPromptBecomesReadyAfterHold() {
        let s = session(.needsInput)
        XCTAssertNil(correct(s, now: 4, claude: claude("idle", at: 2)), "idle not held long enough yet")
        XCTAssertEqual(correct(s, now: 6, claude: claude("idle", at: 2))?.state, .ready)
    }

    func testInterruptedTurnBecomesReadyOnlyAfterStopHookWindow() {
        let s = session(.working)
        XCTAssertNil(correct(s, now: 9, claude: claude("idle", at: 2)), "the Stop hook may still be on its way")
        XCTAssertEqual(correct(s, now: 13, claude: claude("idle", at: 2))?.state, .ready)
    }

    func testMissedDialogBecomesNeedsInput() {
        let fixed = correct(session(.working), now: 8, claude: claude("waiting", at: 4, waitingFor: "input needed"))
        XCTAssertEqual(fixed?.state, .needsInput)
        XCTAssertEqual(fixed?.message, "Has a question for you")
    }

    func testStatusOlderThanStateOrWithinSkewIsIgnored() {
        let s = session(.needsInput)
        XCTAssertNil(correct(s, now: 10, claude: claude("busy", at: -5)), "status from before the prompt")
        XCTAssertNil(correct(s, now: 10, claude: claude("busy", at: 0.5)), "written together with the hook")
    }

    func testMatchingStatusChangesNothing() {
        XCTAssertNil(correct(session(.needsInput), now: 10, claude: claude("waiting", at: 3, waitingFor: "permission prompt")))
        XCTAssertNil(correct(session(.working), now: 10, claude: claude("busy", at: 3)))
        XCTAssertNil(correct(session(.ready), now: 30, claude: claude("idle", at: 3)))
        XCTAssertNil(correct(session(.working), now: 30, claude: claude("shell", at: 3)), "unknown status")
    }

    func testClaudeIgnoresChildProcesses() {
        XCTAssertNil(correct(session(.needsInput), now: 10, child: 5))
    }

    // Codex

    func testCodexChildAfterPromptMeansApproved() {
        let fixed = correct(session(.needsInput, agent: .codex), now: 10, child: 4)
        XCTAssertEqual(fixed?.state, .working)
        XCTAssertEqual(fixed?.stateSince, t0.addingTimeInterval(4))
    }

    func testCodexOlderChildOrOtherStatesAreIgnored() {
        XCTAssertNil(correct(session(.needsInput, agent: .codex), now: 10, child: 0.5), "the hook's own shell")
        XCTAssertNil(correct(session(.needsInput, agent: .codex), now: 10, child: -60), "long running child, e.g. an MCP server")
        XCTAssertNil(correct(session(.working, agent: .codex), now: 10, child: 4))
        XCTAssertNil(correct(session(.needsInput, agent: .codex), now: 10, claude: claude("busy", at: 3)))
    }
}

final class AgentTransitionTests: XCTestCase {
    private func state(_ event: String, _ extra: [String: Any] = [:], previous: AgentSession? = nil) -> (AgentState, String?)? {
        var json = extra
        json["hook_event_name"] = event
        return AgentEvents.transition(event: event, json: json, previous: previous)
    }

    private func previous(_ state: AgentState, message: String? = nil) -> AgentSession {
        let t = Date()
        return AgentSession(agent: .claude, sessionId: "s", cwd: "/tmp", state: state, message: message, pid: nil,
                            hostApp: nil, termProgram: nil, itermSession: nil, tmuxPane: nil,
                            stateSince: t, turnStartedAt: nil, updatedAt: t)
    }

    func testBasicLifecycle() {
        XCTAssertEqual(state("SessionStart")?.0, .idle)
        XCTAssertEqual(state("UserPromptSubmit")?.0, .working)
        XCTAssertEqual(state("PreToolUse", ["tool_name": "Read"])?.0, .working)
        XCTAssertEqual(state("PostToolUse")?.0, .working)
        XCTAssertNil(state("SubagentStop"))
    }

    func testPermissionMessages() {
        let claude = state("PermissionRequest", ["tool_name": "Bash", "tool_input": ["command": "npm test\nmore"]])
        XCTAssertEqual(claude?.0, .needsInput)
        XCTAssertEqual(claude?.1, "Wants to run: npm test")
        let codex = state("PermissionRequest", ["tool_name": "shell", "tool_input": ["command": ["kill", "-9", "123"]]])
        XCTAssertEqual(codex?.1, "Wants to run: kill -9 123")
        XCTAssertEqual(state("PermissionRequest", ["tool_name": "Edit", "tool_input": ["file_path": "/a/b/c.swift"]])?.1,
                       "Wants to use Edit on c.swift")
    }

    func testQuestionsAndPlansNeedInput() {
        XCTAssertEqual(state("PreToolUse", ["tool_name": "AskUserQuestion"])?.0, .needsInput)
        XCTAssertEqual(state("PreToolUse", ["tool_name": "ExitPlanMode"])?.0, .needsInput)
    }

    func testPermissionNotificationKeepsTheSpecificMessage() {
        let prev = previous(.needsInput, message: "Wants to run: make")
        let result = state("Notification", ["notification_type": "permission_prompt", "message": "Claude needs your permission"],
                           previous: prev)
        XCTAssertEqual(result?.1, "Wants to run: make")
        XCTAssertNil(state("Notification", ["notification_type": "idle_prompt"]))
    }

    func testStopAndInterrupt() {
        let stop = state("Stop", ["last_assistant_message": "Done.\nDetails"])
        XCTAssertEqual(stop?.0, .ready)
        XCTAssertEqual(stop?.1, "Done.")
        XCTAssertEqual(state("Interrupt")?.1, "Interrupted")
    }

    func testResumeKeepsPendingReady() {
        XCTAssertNil(state("SessionStart", previous: previous(.ready)))
    }
}
