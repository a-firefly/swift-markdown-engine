# mdnote fork 同步和版本策略

本仓库是由 mdnote 维护的
[`nodes-app/swift-markdown-engine`](https://github.com/nodes-app/swift-markdown-engine)
fork。该 fork 将 mdnote 特有的 TextKit 2 展示和输入行为保留在引擎中，
同时保持与上游之间的边界清晰且可审查。

## 远程仓库和基线

- `origin`：`https://github.com/a-firefly/swift-markdown-engine.git`
- `upstream`：`https://github.com/nodes-app/swift-markdown-engine.git`
- 上游基线：upstream `0.14.0`，commit
  `5ed9dd8d7eea0c77e93a91462836f4a3ef52424c`
- 初始 fork tag：`mdnote-0.1.0-upstream-0.10.0`（历史基线）
- 本次同步分支：`sync/upstream-0.14.0`；人工交互和完整 UI 验收完成前不创建发布 tag。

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

## 0.14.0 同步决策

本次从完整本地 HEAD `4a900d1` 合并固定上游 tag，不包含 tag 后提交。
保留 mdnote 的 AST、Presentation、固定行高、查找背景恢复、图片视口调度、
UUID 链接、大纲、焦点和每文档 undo/redo。

- 格式化和图片命令只通过 coordinator 写回 storage 形态，不得另排 display 文本回写。
- 代码块 token 缓存在每次重建时更新，raw 模式清空，并保留 range 边界保护。
- 表格转义竖线在本地 AST 决定边界；渲染投影不修改原始 cell range。
- 表格元数据缓存与 sourceID 使用精确 UTF-8 字节身份，避免规范等价字符串复用错误的 UTF-16 范围，
  并减少大型混合文档中重复的 Unicode 规范比较。
- 表格宽度事务采用同步协调；渐进加载期间只更新已完成前缀的表格，尾部使用最新宽度
  逐段处理，全文高度测量仍在渐进完成阶段执行，避免额外全文渲染和布局。
- 精确源码键必须对完整 UTF-8 字节散列，不能直接依赖 `Data` 默认散列；共同长表头
  样本曾出现 256 张不同表格只有 1 个哈希，导致缓存查询成本放大和 source ID 碰撞。
- 滚动仍复用任务并保留本地视口扫描和 overlay 保留策略。
- 非渐进重建使用 detached string 和 flattened runs；渐进首屏只批量更新属性，
  不对相同正文重复发出整篇 editedCharacters。局部事务使用 overlap index。
- 未闭合代码 fence 仍延伸至 EOF。本地 AST 已支持渲染、HTML 和 Return 补全，
  因而不采用上游 `f058b63` 针对旧 tokenizer 的未闭合 fence 分类。
- mdnote sourceWhitespace 列表关闭输入辅助后仍渲染；链接目标优先使用宿主配置色。
- 上游宿主滚动恢复需要等待本地渐进加载完成；完成后释放恢复状态，允许 teardown 保存。
- 指令补全请求和行内替换一样，必须在共享 NSTextView 完成文档切换后才应用。
- 指令系统保持可选；mdnote 不注册指令。HighlighterSwift 与 Atom One Light/Dark 保留。

应用侧的同步任务、测试结果和未完成验收见
`../mdnote/Docs/Plan/markdown-engine-0.14.0-upgrade.md`。

新增长文性能基准默认跳过，可单独执行：

```sh
MDE_UPGRADE_BENCHMARK=1 MDE_UPGRADE_MAX_COMPLETE_MS=60000 \
  swift test --filter UpgradePerformanceTests
```

样本为 10,000 段落、约 1.4 MiB 的混合 Markdown；记录首屏、后台完成、输入
P50/P95、滚动、切换和内存。可用 `MDE_UPGRADE_SOAK_SECONDS=300` 追加五分钟观察。
60 s 是本机显式设置的回归门槛；计时为同机 Debug 样本，不能宣称普遍倍数收益。

## 本次候选验证（2026-10-22）

- 性能修复后完整引擎回归：核心 839 tests / 113 suites；公式适配器 1 test，通过。
- 性能修复后应用构建和完整 mdnoteTests（676 tests / 116 suites）通过；完整应用 UI
  19 次执行零失败，其中含 4 次 Light/Dark 启动与混合文档窗口基线。应用测试使用
  `-enableCodeCoverage NO` 避免本机 Xcode profile 收集停滞。升级集成 fixture
  在重开前显式刷新本机缓存，消除防抖写入竞态。
- 环境：Xcode 27.0、macOS 26.7。最低部署版本未改变，尚未实机验收 macOS 14.1。
- 长文后台性能专项通过：标准样本两轮 49.889 / 49.975 s，干净旧版复核 56.750 s；
  两轮通过显式 60 s 门槛。首屏和输入指标接近旧版。早期候选五分钟观察未见持续增长，
  本轮没有重跑五分钟观察，完整手工矩阵仍待验收。
- 跨容器 fixture 访问停滞已由本机 TCC 日志确认为系统授权提示等待；没有修改系统
  权限或沙箱。应用测试修正窗口遮挡、列表重排和输入源指示窗造成的自动化竞态。
- 中文 IME、触控板边缘、修复后五分钟内存观察与其余人工矩阵仍待验收。
- 本分支是未发布同步候选，不创建正式 tag、不推送远程。上述门槛通过后再按版本策略发布。


## 本机 macOS 26.7 选区补充验收（2026-10-23）

- 用户将实机验收目标改为本机 macOS 26.7（25G229）；应用与测试部署目标保持不变。
- 应用保留原生编辑器后，进一步发现切回文档时未恢复光标/选区，正文重建把它移到
  文末。新增真实 NSHostingView 切换测试在原实现中失败，排除了查找面板的影响。
- 引擎按文档保存展示正文和 UTF-16 选区，重建正文及 attributed string 后恢复；
  以完整 UTF-8 字节比较拒绝后台正文或链接展示变化后的旧坐标。选区快照与现有
  `retainedScrollDocumentIds` 保留范围一同修剪，只在有过期状态时重建字典。
- 新增 `DocumentSelectionRestorationTests` 五项，包含查看/编辑模式、同文不同 ID、
  后台规范等价 Unicode 变化、状态释放及渐进长文深层选区。完整核心 844 项 / 114 组、
  公式适配器 1 项通过；应用 676 项单元测试和独立构建通过。
- 本机窗口复核中，第 80 段选区与滚动位置在 A/B 切换后正确恢复；应用新增真实窗口
  替换选区回归通过；最终完整 UI 共 21 次执行、零失败。
- 最终候选标准长文独立复跑后台完成 50.938 s，通过显式 60 s 门槛；附加 300 秒
  观察 RSS 约 1029.44 → 1033.06 MiB，起止增加 0.35%。日志记录起止和峰值，
  不据此宣称连续内存曲线完全无增长。完整指标见应用升级执行记录。
- 系统 UI 自动化初始化曾等待本地认证，用户已接手认证后恢复测试；没有绕过系统
  安全设置。中文 IME 与物理触控板只按实际人工结果记录，不以 ASCII 或模拟滚动代替。
- 仍是未发布的同步分支；不推送、不创建正式 tag、不合入主分支。


## 人工验收完成（2026-10-23）

- 用户在 macOS 26.7 的隔离测试版中，按应用交接步骤完成真实中文组合输入和
  物理触控板检查，明确反馈两项通过，并确认原输入法已恢复。
- 结合上述自动、性能和本机手工结果，升级验收门槛已完成。当前仍为本地未发布
  同步候选；版本命名、主分支合入、不可变 tag 与推送另按发布安排执行。
