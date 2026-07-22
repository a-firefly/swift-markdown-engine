# mdnote fork 同步和版本策略

本仓库是由 mdnote 维护的
[`nodes-app/swift-markdown-engine`](https://github.com/nodes-app/swift-markdown-engine)
fork。该 fork 将 mdnote 特有的 TextKit 2 展示和输入行为保留在引擎中，
同时保持与上游之间的边界清晰且可审查。

## 远程仓库和基线

- `origin`：`https://github.com/a-firefly/swift-markdown-engine.git`
- `upstream`：`https://github.com/nodes-app/swift-markdown-engine.git`
- 上游基线：upstream `0.10.0`，commit
  `665f7c46aa4933fdf714f558ef975067f7932421`
- 基线 tag：`mdnote-0.1.0-upstream-0.10.0`

开发期间，应用通过本地 Swift Package 引用使用该 checkout。发布 mdnote
版本时必须引用不可变的 fork tag，不得使用未锁定的分支。

## 版本策略

fork 版本使用 `mdnote-X.Y.Z-upstream-A.B.C` 格式的 tag。fork 行为发生
变更时递增 mdnote 版本；只有在完成一次上游同步后，才更新 upstream
版本后缀。发布说明中必须记录上游 commit，以及同步过程中的冲突处理决策。

## 上游同步流程

1. 从干净的 `main` 分支开始，并获取两个远程仓库的最新内容：

   ```sh
   git fetch origin --tags
   git fetch upstream --tags
   ```

2. 从当前 fork 发布 tag 创建 `sync/upstream-A.B.C` 分支。
3. 使用 `--no-ff` 合并选定的上游发布 commit。不得将未经审查、持续变动的
   分支直接合并到 `main`。
4. 按以下顺序处理冲突：Parser/AST 契约、Presentation、Input/Coordinator
   行为、可选适配器，最后是文档。
5. 运行下方所有验收门槛，并手动执行 mdnote 编辑器基线。
6. 合并同步分支，创建下一个不可变的 mdnote tag，推送分支和 tag，然后
   更新应用中锁定的 package 版本。

## 必须通过的验收门槛

```sh
swift test
xcodebuild test -scheme mdnote -destination 'platform=macOS'
```

同时检查 Light/Dark 视觉测试附件，并执行应用仓库
`Docs/Baseline/textkit2_editor_manual_baseline.md` 中记录的手动交互矩阵。

核心 `MarkdownEngine` target 必须保持不强制引入任何第三方运行时依赖。
HighlighterSwift 和 SwiftMath 必须继续分别位于可选产品
`MarkdownEngineCodeBlocks` 和 `MarkdownEngineLatex` 之后。
