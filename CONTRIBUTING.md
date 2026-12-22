# Contributing

You need Swift 6.2 or later. There is nothing else to install.

```sh
swift build
swift test
swift format --in-place --recursive Package.swift Sources Tests Examples
swift format lint --strict --recursive Package.swift Sources Tests Examples
```

Before opening a pull request:

- Run the formatter, the linter and the tests. All must pass without warnings.
- Add tests for changed behaviour. Tests must not call the real API.
- Add a line to `CHANGELOG.md` if users will notice the change.
- Don't edit `Sources/Anthropic/Generated` by hand. Change `Scripts/generate_types.py` and run it, which needs Python 3 and a checkout of the Anthropic Python SDK.
- Don't add dependencies without discussing it in an issue first.

Code must build on Linux and Apple platforms. Say in the pull request which ones you tested.

Contributions are licensed under the Apache License 2.0.
