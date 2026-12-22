# Verifying on macOS

Instructions for a coding agent, or a person, checking this package on a Mac. Everything so far was built and tested on Linux (Swift 6.4.4, aarch64). **Nothing has run on an Apple platform.** The goal is to find out what differs, fix it, and record the result.

Read `CLAUDE.md` first for the project's rules.

## Paths

| What | Path |
|---|---|
| Package on the Mac | Probably `/Volumes/Work/swift-anthropic` |
| Python SDK on the Mac, the reference for behaviour | Probably `/Volumes/Work/anthropic-sdk-python` |
| The same folders in the Linux container | `/work/swift-anthropic`, `/work/anthropic-sdk-python` |
| Mac build output | `/tmp/swift-anthropic-mac` |

The Mac paths are inferred from the container's mount table. Confirm them:

```sh
cd /Volumes/Work/swift-anthropic && git status && git log --oneline -5
```

**Always pass `--scratch-path` on the Mac** when you work in the shared folder. `.build` and `Examples/Chat/.build` hold Linux output, and both systems would write to them. A separate `git clone` avoids this.

## Requirements

- macOS 26 or later
- Xcode 26 or later, with the iOS platform installed. `swift --version` must say 6.2 or later.
- For the live checks, an Anthropic API key from Dylan. Pass it only as an environment variable. Never write it to a file or commit it.

```sh
sw_vers; xcodebuild -version; swift --version; xcode-select -p
```

## Steps

Run them in order. Record failures, but carry on where you can.

### 1. Build and test on macOS

```sh
swift build --scratch-path /tmp/swift-anthropic-mac
swift test --scratch-path /tmp/swift-anthropic-mac
swift build -c release --scratch-path /tmp/swift-anthropic-mac
```

Expected: no warnings, and `Test run with 52 tests in 7 suites passed`, with `longSilenceIsAllowed` skipped. An XCTest summary of 0 tests may be printed first; ignore it.

### 2. Repeat runs and the thread sanitizer

```sh
for i in $(seq 10); do swift test --skip-build --scratch-path /tmp/swift-anthropic-mac 2>&1 | grep 'Test run with'; done
swift test --sanitize=thread --scratch-path /tmp/swift-anthropic-mac-tsan
```

On Linux the sanitizer reports false races, because it doesn't understand Swift's `Mutex` there. On macOS, treat a report as real until you have shown otherwise.

### 3. Long silence

```sh
ANTHROPIC_TEST_SILENCE=75 swift test --scratch-path /tmp/swift-anthropic-mac --filter longSilenceIsAllowed
```

This takes 75 seconds. It shows that a request's own timeout applies, and not the session's default of 60 seconds. On Linux it has run with only 8 seconds, so it is unproven there too.

### 4. iOS

```sh
xcodebuild -list
xcodebuild build -scheme SCHEME -destination 'generic/platform=iOS' -derivedDataPath /tmp/swift-anthropic-ios
xcrun simctl list devices available
xcodebuild test -scheme SCHEME -destination 'platform=iOS Simulator,name=DEVICE' -derivedDataPath /tmp/swift-anthropic-ios
```

Take `SCHEME` from the first command and `DEVICE` from the third. The device build must pass. The tests should pass in the simulator too, including those that use a server on localhost.

### 5. Lint

```sh
swift format lint --strict --recursive Package.swift Sources Tests Examples
```

A different Swift version can format differently. If only layout differs, note the version and don't reformat the project.

### 6. Live checks

Use Haiku, as `CLAUDE.md` says. With `ANTHROPIC_API_KEY` set:

```sh
cd Examples/Chat
printf '%s\n' "What is 17*23? Think first." "What time is it in Tokyo? Use the tool." "What was my first question?" \
  | swift run --scratch-path /tmp/swift-anthropic-mac-chat Chat
```

Check that text appears in pieces, a `[thinking]` line has text, a `[tool]` line appears and its result is used, and the last answer remembers the first question. Thinking is up to the model, so ask a harder question if none appears.

Then check with a small temporary program outside the repository:

1. A wrong key throws `AnthropicError.status` with status 401.
2. Creating and dropping 20 clients that each make one HTTPS request doesn't crash. That crashed on Linux until all transports shared one session.
3. Ten streams at once from one client all finish.
4. Cancelling a stream throws `CancellationError` promptly.

## Where differences are likely

`URLSession` on Linux is a separate implementation, so begin with `Sources/Anthropic/URLSessionTransport.swift`.

| Area | What to look for | If it fails |
|---|---|---|
| Compiling | `Sendable` errors, because Apple's Foundation is annotated differently | Fix the annotation. Don't silence it with `@unchecked` unless you can explain why it is safe |
| `authorization` header | Apple's documentation reserves it for `URLSession`. `sendsBodyAndHeaders` checks that it is sent | Report it: there is no simple replacement |
| Redirects | The transport refuses all of them and repeats same-origin ones itself. `redirect…` tests cover this | Check that a refused redirect returns the 3xx response |
| Buffering | Apple may hold back small amounts of data. `eventsArriveBeforeTheResponseEnds` covers it | Look at the content type first: `text/event-stream` should not be buffered |
| Timeouts | Step 3, and `silenceTimesOut` | Set `configuration.timeoutIntervalForRequest` to a high value |
| Plain HTTP | App Transport Security may block the test server, most likely in the iOS simulator | Allow local networking for the tests only. Never weaken it in the library |
| Fixtures | `fixturesAreBundled` expects 17. Xcode places resources differently from `swift build` | See `fixtureFolder` in `ServerSentEventTests.swift` |
| Test server | `LocalServer` in `Support.swift` has Darwin branches that have never been compiled | Fix it under `#if canImport(Darwin)` |

## Making patches

You may patch what fails.

- Keep Linux working. Put platform code behind `#if canImport(Darwin)` or `#if canImport(FoundationNetworking)`, and prefer code that works on both.
- Don't add dependencies, change the public API, or edit `Sources/Anthropic/Generated`.
- Don't weaken, skip or delete a test to make it pass. If a test is wrong on macOS, explain why in the commit.
- Add a test for each bug you fix.
- Make one commit per fix, on a branch called `macos-verification`. Run the format and lint commands first.
- Afterwards, `swift test` must be run again on Linux. Say so in your report if you can't do it.

## Report

Update the status in `PORTING.md` with what was verified, on which versions. Correct the README's requirements section, which says the package hasn't been built on an Apple platform. Then give Dylan:

- the versions of macOS, Xcode and Swift
- the result of each step, with the full output of failures
- each patch, with its cause
- anything you skipped, and why

It is verified when steps 1 to 4 and 6 pass and Linux still passes.
