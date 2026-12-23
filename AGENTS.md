# Cuprum

Cuprum aims to provide Metal graphics for x86_64 macOS guests on unmodified QEMU running on Linux.

When this file and the code disagree, follow the code and report the difference.

## Architecture notes

- Treat the [driver design](docs/architecture.md) as planned until guest tests demonstrate the behaviour you claim.
- Keep IOKit work in C++ and Metal interfaces in Objective-C or Objective-C++. Target Vulkan through Mesa Venus.
- Limit changes to graphics. Leave Apple guest services and UTM SPICE integration to their respective projects.
- Cite upstream specifications and source directly. Before importing code, verify that its licence permits use under GPL-3.0-only and preserve required notices.
- Keep the headers in `vendor/nullmoth` byte-identical to the pinned upstream files. Make adaptations in Cuprum code instead.

## Build and test

- See the [development guide](docs/development.md) for setup.
- Use `just check` for lint, pinned header checksums and whitespace in staged and unstaged Git diffs.
- Use `just lint` for shell scripts, GitHub Actions workflows and clang-format checks on C, C++, Objective-C and Objective-C++ sources and headers.
- Do not report `just build` or `just test` as driver validation. Tailor provides both recipes even when no build or tests exist.
- Put Cuprum-specific recipes in `justfile` because Tailor regenerates files marked `Managed by Tailor`.

## PR and commit conventions

Use Conventional Commits. Before starting a feature, check the accepted issue requirement and exemptions in [CONTRIBUTING.md](CONTRIBUTING.md).
