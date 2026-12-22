# Contributing

You need Swift 6.2 or later. There is nothing else to install.

```sh
swift build
swift test
swift format --in-place --recursive Package.swift Sources Tests
swift format lint --strict --recursive Package.swift Sources Tests
```

Before opening a pull request:

- Run the formatter, the linter and the tests. All must pass without warnings.
- Add tests for changed behaviour. Tests must not call the real API.
- Add a line to `CHANGELOG.md` if users will notice the change.
- Don't add dependencies without discussing it in an issue first.

Code must build on Linux and Apple platforms. Say in the pull request which ones you tested.

Contributions are licensed under the Apache License 2.0.
