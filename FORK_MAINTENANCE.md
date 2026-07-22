# mdnote fork maintenance

This repository is the mdnote-maintained fork of
[`nodes-app/swift-markdown-engine`](https://github.com/nodes-app/swift-markdown-engine).
The fork keeps mdnote-specific TextKit 2 presentation and input behavior in the
engine while preserving a reviewable upstream boundary.

## Remotes and baseline

- `origin`: `https://github.com/a-firefly/swift-markdown-engine.git`
- `upstream`: `https://github.com/nodes-app/swift-markdown-engine.git`
- upstream baseline: upstream `0.10.0`, commit `665f7c46aa4933fdf714f558ef975067f7932421`
- baseline tag: `mdnote-0.1.0-upstream-0.10.0`

The application consumes this checkout through a local Swift Package reference
during development. Published mdnote revisions must use an immutable fork tag,
never an unpinned branch.

## Version policy

Fork releases use `mdnote-X.Y.Z-upstream-A.B.C` tags. Increment the mdnote
version for fork behavior changes and update the upstream suffix only after a
completed upstream sync. Record both the upstream commit and any conflict
decisions in the release notes.

## Upstream sync procedure

1. Start from a clean `main` and fetch both remotes:

   ```sh
   git fetch origin --tags
   git fetch upstream --tags
   ```

2. Create `sync/upstream-A.B.C` from the current fork release tag.
3. Merge the selected upstream release commit with `--no-ff`. Do not merge an
   unreviewed moving branch directly into `main`.
4. Resolve conflicts in this order: parser/AST contracts, presentation,
   input/coordinator behavior, optional adapters, then documentation.
5. Run the gates below and manually execute the mdnote editor baseline.
6. Merge the sync branch, create the next immutable mdnote tag, push the branch
   and tag, then update the application's package pin.

## Required gates

```sh
swift test
xcodebuild test -scheme mdnote -destination 'platform=macOS'
```

Also verify the light/dark visual attachments and the manual interaction matrix
documented in the application repository at
`Docs/Baseline/textkit2_editor_manual_baseline.md`.

The core `MarkdownEngine` target must remain free of mandatory third-party
runtime dependencies. HighlighterSwift and SwiftMath stay behind the optional
`MarkdownEngineCodeBlocks` and `MarkdownEngineLatex` products respectively.
