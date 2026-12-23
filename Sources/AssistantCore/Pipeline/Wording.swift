import Foundation

/// The words for problems: what happened, and what to do about it.
public enum Wording {
    public static func engineProblem(_ failure: RunFailure, engine: EngineID) -> (need: String, why: String, action: String?) {
        let program = engine.programName, command = engine == .claudeCode ? "claude" : "codex"
        let login = engine == .claudeCode ? "claude auth login" : "codex login"
        switch failure {
        case .notInstalled:
            let install = engine == .claudeCode ? "curl -fsSL https://claude.ai/install.sh | bash" : "npm install -g @openai/codex"
            return ("\(program) isn't installed on this Mac",
                    "The app uses it to read your code. Install it in Terminal, sign in, then press Try again.", install)
        case .tooOld(let version):
            return ("\(program) \(version) is too old", "The app needs a newer version to keep runs safe. Update it, then press Try again.",
                    engine == .claudeCode ? "claude update" : "npm install -g @openai/codex@latest")
        case .signedOut:
            return ("\(program) is signed out", "Requests wait until you sign in. Run this in Terminal, then press Try again.", login)
        case .notSubscription:
            return ("\(program) isn't using your subscription",
                    "It's set up with an API key or another provider, which can cost extra. Sign in with your \(engine.subscriptionName) "
                    + "plan, then press Try again.", login)
        case .cantConfirmSignIn(let reason):
            return ("The app can't tell who is signed in to \(program)", "\(reason) Try it in Terminal, then press Try again.", command)
        case .planLimit(let resets):
            let time = resets.map { "Requests carry on by themselves at about \($0.formatted(date: .omitted, time: .shortened))." }
                ?? "Requests try again by themselves every half hour."
            return ("Your \(engine.subscriptionName) plan has reached its limit", time, nil)
        default:
            return ("\(program) has a problem", runProblem(failure), nil)
        }
    }

    /// Shown on a request that got stuck.
    public static func runProblem(_ failure: RunFailure) -> String {
        switch failure {
        case .serviceBusy: "The AI service was too busy. Nothing is lost. Try again in a few minutes."
        case .noAnswer: "The run ended without an answer, twice. Try again, or make the request smaller."
        case .badAnswer(let detail): "The answer couldn't be used, twice. \(detail)"
        case .turnLimit: "The run needed more steps than allowed. Try again, or narrow the request."
        case .timedOut: "The run took too long and was stopped. Try again."
        case .conversationGone: "The conversation couldn't be continued. Try again to start it fresh."
        case .unsafeTools(let tools):
            "The run was stopped because it had tools it shouldn't have\(tools.isEmpty ? "" : ": \(tools.joined(separator: ", "))"). "
                + "This can happen after an update. Please report it."
        case .notAllowed(let reason): reason
        case .crashed(let detail): "The run ended unexpectedly. \(detail)"
        case .other(let detail): detail
        case .notInstalled, .tooOld, .signedOut, .notSubscription, .cantConfirmSignIn, .planLimit:
            "Claude Code or Codex needs your attention first."
        }
    }
}
