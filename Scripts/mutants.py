import subprocess, sys
S = "Sources/AssistantCore/"
mutants = [
 (S+"Engine/RunCenter.swift", "!stopRequested.contains(run.id) && saved(run.id)?.state == .queued", "true", "RaceTests"),
 (S+"Engine/ChildProcess.swift", " | POSIX_SPAWN_SETSIGMASK", "", "ProcessTests.testAChildHearsASignalFromAnyThread"),
 (S+"Store/Schema.swift", "    INSERT INTO request_search (request_search, rank) VALUES ('secure-delete', 1);\n", "", "HistoryTests.testDeletingLeavesNothingBehind"),
 (S+"Engine/StreamFollower.swift", "                        if isUnsafe { continue }\n", "", "FollowerTests.testAnUnsafeRunIsKilledWhateverItSaysNext"),
 (S+"Engine/RunCenter.swift", "        guard mayStart(run) else { return }\n        do {", "        do {", "RaceTests"),
 (S+"Services/History.swift", "                try store.deleteSegments(of: id, in: meeting.id)\n", "", "PromptTests.testRemovingAProjectDoesntHandItsPartOfAMeetingToTheOther"),
 (S+"Engine/ChildProcess.swift", "var result: [String: String] = [:]\n", "var result = own\n", "PromptTests.testTheEnvironmentHoldsNoKeys"),
 (S+"Services/ChangeFlow.swift", "guard checks.takesWork, var change = try store.change(id), change.state == .editing,", "guard checks.takesWork, var change = try store.change(id),", "ChangeTests.testTwoAnswersAtOnceRunTheCommandsOnce"),
 (S+"Engine/RunCenter.swift", "        if case .failed = outcome, stopRequested.contains(run.id) || !isWanted(run) { outcome = .stopped }\n", "", "RaceTests"),
]
mutants = [m for m in mutants if "RaceTests" in m[3] or "secure" in m[1]]
for path, old, new, test in mutants:
    text = open(path).read()
    assert text.count(old) == 1, (path, old, text.count(old))
    open(path, "w").write(text.replace(old, new))
    build = subprocess.run(["swift", "build", "--build-tests"], capture_output=True, text=True)
    if build.returncode: print("MUTANT didn't build:", old.strip()[:80], build.stdout[-800:])
    else:
        r = subprocess.run(["swift", "test", "--skip-build", "--parallel", "--filter", "(" + test.replace(".", "/") + ")"], capture_output=True, text=True)
        print("MUTANT", "caught " if r.returncode else "MISSED", old.strip()[:90], "|", test, flush=True)
    open(path, "w").write(text)
