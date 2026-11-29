# Contributing

Thank you for helping with Tessera. This repository is the Swift package; the Kotlin core, the releases, the issues and the contribution guide live in the [main repository](https://github.com/lightine-io/tessera). Start with [its contribution guide](https://github.com/lightine-io/tessera/blob/main/CONTRIBUTING.md).

What is different here:

- Open issues in the main repository, also for the Swift layer.
- A change here that users notice (an API, behaviour, a string on screen) also needs a line under `[Unreleased]` in the main repository's `CHANGELOG.md`, in a pull request there; name that pull request in this one.
- The package builds against the framework of the latest Tessera release. To test against a framework built from the main repository's sources, run `scripts/test-swift-against-local-framework.sh` in the main repository (it sets `TESSERA_LOCAL_XCFRAMEWORK=1` for this package).
