import SwiftUI

enum TaskSamples {
    static let samples = [
        BoardTask(id: "task-170", title: "Fix the login redirect",
                  activity: "Tracing where the session cookie is dropped",
                  agent: "Fable 5.2", phase: .working, mark: 6,
                  change: .init(pullRequest: 142, added: 214, removed: 38, files: 6),
                  chat: [.init(request: "After login I land on the home page, not where I was",
                               answer: "Reproduced. The return address is lost on the way through the sign-in page."),
                         .init(request: "Does it happen with Google sign-in too?",
                               answer: "Yes, both ways in. The cause is shared."),
                         .init(request: "Keep the fix small, no refactor",
                               answer: "Agreed. One change in the redirect handler, plus a test."),
                         .init(request: "Where is the cookie dropped?",
                               answer: "The session cookie is set for the bare domain, the redirect goes to www. The browser does not send it there, so the app sees no session and falls back to the home page."),
                         .init(request: "Explain why it only breaks on www",
                               answer: """
                               A cookie belongs to the **exact host** that set it unless it is told otherwise.

                               ## What happens

                               1. Sign-in runs on the bare domain, so the cookie is stored for `example.com` only.
                               2. The redirect sends you to `www.example.com`. The browser treats it as a different host and sends no cookie.
                               3. The app sees a visitor without a session and shows the home page.

                               That is why it looked random: it depended on *which address you opened first*.

                               ## Check it yourself

                               ```bash
                               printf 'Which host? '; read host; curl -sI "https://$host" | head -3
                               ```

                               ## The fix

                               ```ts
                               res.cookie("session", token, {
                                 domain: ".example.com", // was: unset
                                 httpOnly: true,
                               })
                               ```

                               | Signed in on | Lands on | Before | After |
                               | --- | --- | --- | --- |
                               | bare | www | home page | return address |
                               | www | www | return address | return address |

                               - [x] Reproduced on both hosts
                               - [ ] Test that signs in on one host and lands on the other

                               > Nothing else changes: no refactor, as you asked.
                               """)]),
        BoardTask(id: "task-171", title: "Add keyboard shortcuts",
                  activity: "Asks which keys are already taken",
                  agent: "Astra 6.3", phase: .working, palette: .lagoon, mark: 2,
                  change: .init(pullRequest: nil, added: 47, removed: 12, files: 3),
                  chat: [.init(request: "Add shortcuts for switching projects",
                               answer: "Which keys are already taken in your setup? I see ⌘0 and ⌘1–9 in the app.")]),
    ]
}
