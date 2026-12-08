# Product

<!-- impeccable:product-schema 1 -->

## Platform

web

## Users

Zig backend developers building web services, and Python backend developers considering Zig for more performance.

## Product Purpose

Korent is a web framework for building backend applications in Zig 0.16.0. It brings routing, validation, database models, authentication, templates, storage, and background jobs into one framework.

## Positioning

Korent began when its creator, a Python developer, wanted more performance and started building a web framework in Zig. The project is compile-time typed and aims to support complete web applications rather than only routing.

## Operating Context

Developers use Korent in Zig web services and consult the website docs, examples, changelog, and GitHub releases. The docs website is statically built. Contributor setup and test workflow are documented in `CONTRIBUTING.md`.

## Capabilities and Constraints

- The framework targets Zig 0.16.0 and supports Linux, Windows, and macOS.
- The docs site should present release notes from the repository changelog and link to GitHub releases.
- Contributions should follow the existing Zig test/build workflow in `CONTRIBUTING.md`.

## Evidence on Hand

- `README.md` documents the framework, feature set, and Zig target.
- `CONTRIBUTING.md` documents prerequisites, project layout, and contribution workflow.
- `CHANGELOG.md` and the GitHub Releases page provide release history.
- The creator's origin story was supplied directly: they came from Python, wanted more performance, and started building Korent in Zig.

## Product Principles

- Build around Zig's compile-time type system.
- Provide the core pieces needed to build complete backend services.
- Make the transition into Zig web development approachable to both Zig developers and Python developers seeking more performance.
- Publish verifiable release notes and a clear contribution workflow.
