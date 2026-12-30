---
description: AuraWall (macOS 原生桌面壁纸管理与智能调度工具) AI Agent 架构规范、开发约束与视觉验收指南
---

# AGENTS.md — AuraWall 工程协作与架构规范

本文档为在本仓库工作的 AI Coding Agent 提供项目架构上下文、常用构建测试指令、核心工程红线与视觉验收标准。修改代码前请务必遵循以下规范。

---

## 1. 语言、编辑与版本管理硬性准则

1. **全中文输出规范**：所有分析过程、方案说明、代码注释、用户回复以及 **Git Commit Message** 必须统一使用中文；代码中的类型名、变量名、函数名等标识符保持标准英文命名。
2. **局部增量编辑**：修改任何已存在的文件时，**必须使用局部编辑工具（如 `edit_file`）**，严禁全量覆盖重写已有文件，以免丢失既有逻辑、注释与格式；仅在创建全新文件时使用新建写入。
3. **文档命名规范**：除 `README.md`、`AGENTS.md` 等行业强制标准约定文件名外，在 `docs/` 等目录下新建方案、报告或指南文档时统一使用**中文文件名**。
4. **按里程碑规范提交**：完成独立功能或修复并通过编译与单元测试后，及时使用清晰的中文 Commit Message（如 `feat: ...` / `fix(ui): ...` / `perf: ...`）进行版本管理，保持工作区干净（`/.build`、`/.worktrees` 与 `/build` 已由 `.gitignore` 忽略，请勿强行提交构建产物）。
5. **分级研发交付流程（按变更规模灵活把控）**：
   - **较大功能变更 / 复杂重构 / 重要 Bug 修复**：严禁直接在 `main` 主工作区开发，必须走完 **「建 Issue → 建 Worktree 隔离开发 → 全量验证 → 提 PR → 自行解决冲突并合并 PR → 关闭 Issue → 清理 Worktree」** 完整闭环（详见第 5 节 SOP）。
   - **轻量微调（简单几行代码修正、文案/配置微调、纯文档更新）**：无需繁琐建单与开 Worktree，在确保编译/测试无误后可直接在 `main` 提交并推送（`git push`）至远端。

---

## 2. 模块划分与核心职责

项目采用 Swift Package Manager（`macOS 14.0+`）组织，确保所有业务逻辑与 UI 视图均可被测试 Target 直接加载验证：

- **`Sources/AuraWallCore`（核心库 Target）**
  - `Models/`：
    - `Enums.swift`：12 标准色系、明暗度、冷暖调、画幅比例（`≥ 2.02` 判定为 `21:9` 超宽屏）、清晰度分级、缩放填充模式、环境状态枚举与 `NSColor` 氛围底色扩展。
    - `RuleDefinitions.swift`：可序列化的动态筛选条件 `SmartFilterCriteria`、模块化触发条件集 `RuleConditionSet`（含跨午夜时间窗口）、环境快照 `EnvironmentSnapshot` 与网页采集通信载荷。
    - `WallpaperModels.swift`：SwiftData `@Model` 实体（`WallpaperItem` 含解耦路径的 `contentHash`、`AlbumItem`、`SourceFolderItem`、`ScheduleRuleItem`）。
    - `MetadataCenterModels.swift`：跨设备单图附属元数据记录 `WallpaperMetadataRecord`、离线快照归档 `MetadataSnapshotArchive` 与自部署同步协议 DTO。
    - `RecommendationModels.swift`：灵感推荐候选壁纸、可解释推荐理由、端侧分簇审美画像 `UserTasteProfile`、负反馈记忆库、每日特辑快照与零污染桌面试映会话模型。
  - `Services/`（按六大业务域分门别类组织）：
    - `Library/`（图库存储、缓存、监听与去重）：
      - `StorageService.swift`：托管图库与外部引用路径管理、分块采样快速 SHA-256 内容指纹、外部引用元数据指纹、云盘 `SF_DATALESS` 仅在线文件跳过保护、本地文件名多平台元数据智能推断。
      - `ThumbnailCache.swift`：双级缩略图缓存（一级线程安全 `NSCache` 同步直出 + 二级磁盘缓存 + `CGImageSourceCreateThumbnailAtIndex` 硬件一步降采样）。
      - `FolderMonitor.swift`：基于 `FSEvents` 的零轮询防抖文件夹实时同步监听器。
      - `DuplicateDetectionService.swift`：三级漏斗式重复图片检测及多维画质择优评分服务。
      - `QuickLookPreviewCoordinator.swift`：原生空格键 QuickLook 大图速览桥接器。
    - `AI/`（端侧色彩聚类、智能视觉定焦与多引擎视觉打标）：
      - `ImageAnalyzer.swift`、`AnimeQualityAndStyleService.swift`、`CamieTaggerService.swift`、`WDTaggerService.swift`、`AnimeTagKnowledgeBase.swift`、`AnimeTagCompressedLexicon.swift`：后台并发限流（8 槽位）离线分析管线，执行 **12 色系宏观汇聚投票 + 同色系代表色优选** 色彩聚类、**L1 `YOLOv8n-AnimeFace` 二次元锁脸 + L2 头肩骨骼 + L3 注意力显著性热力峰值** 三级视觉焦点定位，以及 **Camie-Tagger-v2 旗舰引擎 / WD-SwinV2-Tagger-v3 轻量 CoreML 引擎 + macOS `Vision` 保底** 的多档位打标与跨语种逆向检索词桥。
    - `Collector/`（网页采集、站点凭证与逆向搜原图）：
      - `LocalCollectorServer.swift`、`SiteURLParser.swift`、`SiteCredentialService.swift`：基于 `Network.framework` 的 `127.0.0.1:27182` 本地 HTTP 接收服务、多站点 Cookie/API 密钥智能解析校验与防盗链下载器。
      - `PlatformMetadataFetcher.swift`：拉取 Pixiv（`?lang=zh` 官方中文标签翻译 + 原始命名）、Wallhaven、Konachan/Yande.re 元数据。
      - `OriginalImageSearcher.swift`：全网逆向「搜原图」双层服务（内置 IQDB / Danbooru / Moebooru / SauceNAO / Trace.moe 穿透与五大外部视觉引擎直达）。
    - `Recommendation/`（端侧审美画像与多源同画风推荐发现）：
      - `UserTasteProfileBuilder.swift`、`DislikeSteeringEngine.swift`、`RecommendationService.swift`：端侧喜爱权重 + 60 天半衰期衰减 + TF-IDF 泛词抑制分簇画像引擎、基于本地壁纸数量的连续贝叶斯惯性护盾与 `Vision` 三维画风排斥转向引擎，以及 Pixiv 协同相似 / 喜爱画师 / Danbooru / Konachan / Wallhaven 多图站礼貌召回、四重视觉去重与 MMR 多样性重排服务。
    - `Scheduling/`（环境感知、规则裁决与多屏渲染）：
      - `ContextMonitor.swift`、`RuleEngine.swift`、`WallpaperApplier.swift`：多维系统环境实时监听、纯函数优先级规则裁决与 `NSWorkspace` 多屏原生渲染。
    - `Sync/`（图片元数据中心与跨设备同步）：
      - `MetadataCenterService.swift`：基于纯内容指纹 `contentHash` 的本地 O(1) 元数据记忆库、离线单文件 `.aurawallmeta.json` 导入导出，以及对接外部自部署 PostgreSQL 同步中心的 Outbox Push / `server_seq` 增量 Pull 客户端。
  - `AppState/`：`AppCoordinator.swift`、`AppCoordinator+MetadataCenter.swift` 与 `AppCoordinator+Discover.swift` 全局状态协调中枢。
  - `Views/`：按 `Discover/`、`Gallery/`、`Rules/`、`Collector/`、`Duplicates/`、`Settings/`、`MenuBar/`、`Theme/` 分组组织的原生 SwiftUI 视图。
- **`Sources/AuraWallApp`（可执行 App Target）**
  - `AuraWallApp.swift`：管理独立主窗口与 `MenuBarExtra(.window)`，实现关闭主窗口自动隐藏 Dock 图标并保持菜单栏后台常驻。
- **`server/` 与 `deploy/`（可选自部署元数据中心服务端）**
  - Go + PostgreSQL 轻量元数据同步服务与 Docker Compose 一键编排（Bearer `API_TOKEN` 鉴权，仅存储纯图片附属元数据，不存原图文件）。
- **`extension/`**：标准 Manifest V3 Chromium 原图采集扩展（`background.js`、`content.js`、`popup.js`）。
- **`assets/`**：高清 Retina 应用图标 `AppIcon.icns` 与官方品牌徽标 `AppLogo.png`。
- **`Tests/AuraWallTests/`**：核心单元测试（`AuraWallCoreTests.swift`、`MetadataCenterTests.swift`、`RecommendationTests.swift`）与全界面离屏 AppKit 窗口 PNG 快照生成器。

---

## 3. 构建、测试与实机打包指令

```bash
# 1. 运行全套自动化单元测试（每次提交前必跑，确保 0 错误 0 警告）
swift test

# 2. 导出全页面多尺寸真实 AppKit 窗口 PNG 快照（修改任何 UI 布局后必跑！）
AURAWALL_SNAPSHOT_DIR="/tmp/aurawall_snapshots" swift test --filter testRenderUISnapshotsIfNeeded

# 3. 校验浏览器扩展 JavaScript 与 Manifest 语法及 Go 同步服务端单元测试
node --check extension/background.js && node --check extension/content.js && node --check extension/popup.js && python3 -m json.tool extension/manifest.json > /dev/null
(cd server && go test -race ./...)

# 4. 编译 Release 全量优化版、自动匹配持久化证书签名并同步更新 /Applications/AuraWall.app（传 INSTALL_TO_APPLICATIONS=0 可仅打包至 build/）
#    首次在本机开发建议先运行一次 ./scripts/setup_local_cert.sh 创建家族共享持久化签名证书，避免重编译后 macOS TCC 掉权限
./scripts/build_app.sh

# 5. 热重启正式应用并验证本地采集服务健康状态
pkill -x AuraWall || true
open build/AuraWall.app
sleep 2 && curl -s http://127.0.0.1:27182/api/v1/status
```

---

## 4. 关键架构红线与防踩坑指南（必须遵守）

### 4.1 SwiftUI / AppKit 布局与交互红线
- **禁止回退使用 `NavigationSplitView` 包裹自定义 `ScrollView` 侧边栏**：在新版 macOS Liquid Glass 窗口架构下，`NSSplitViewItem` 会向自定义 `ScrollView` 注入浮动工具栏安全区偏移，导致侧边栏鼠标点击热区（Hit-Testing）向下错位约 `52pt`，并在标题栏左下角产生突兀的内凹圆弧。必须保持 `MainWindowView` 当前确定性的 **`VStack + Divider + HStack` 三栏布局**。
- **窗口最小尺寸与防裁切约束**：主窗口保持 `.frame(minWidth: 1200, minHeight: 700)`；多胶囊筛选栏必须使用 `FlowTagLayout` 流式自动换行布局，**禁止使用会切掉半颗圆点或半截胶囊的横向 `ScrollView` 或超宽单行 `HStack`**。
- **`Menu` 控件防拉伸**：在 macOS SwiftUI 中，所有放置在 `HStack` 或工具栏内的 `Menu` 下拉组件**必须显式附加 `.fixedSize()`**，否则会被系统拉伸占满整行剩余空白。
- **极端比例图片预览框防溢出**：渲染超长竖图（如 `1693×4096`）或超宽带鱼屏图（`3440×1440`）的固定高度 `.fill` 容器，必须通过 `GeometryReader` 或 `Color.clear.frame(height:).overlay { AsyncThumbnailView(...) }.clipped()` 严格锁定容器边界。
- **SF Symbols 图标校验 & 视觉快照必检**：新增或修改任何 UI 界面后，必须运行 `AURAWALL_SNAPSHOT_DIR` 快照测试并实际查看生成的 PNG 截图，确认无文字截断（`...`）、无边缘裁切、无无效 SF Symbol 空白图标。

### 4.2 性能、存储与网络限流红线
- **严禁解码原图渲染列表**：任何列表、卡片与预览视图严禁直接调用 `NSImage(contentsOf:)` 加载 4K/8K 原图，必须统一使用 `AsyncThumbnailView` 走 `ThumbnailCache` 硬件降采样。
- **SwiftData 零 N+1 与批量提交**：`@Model` 字段底层坚持使用基础标量类型 + 计算属性包装枚举，壁纸标签内聚存储于 `WallpaperItem.tagsData`（写入时须调用 `WallpaperItem.deduplicateTags` 去重）；任何涉及百张以上的批量分析或同步任务，必须放到后台异步执行并按 **每 10~24 条分批 `modelContext.save()`**，严禁逐条在主线程高频落盘。
- **CloudStorage 云盘安全读取**：扫描本地目录（尤其是 `~/Library/CloudStorage/OneDrive-...` 或 iCloud Drive）时，必须保留 `lstat` 对 `SF_DATALESS (0x40000000)` 标志位的检查，绝不强行读取仅在线未下载占位文件以免触发大规模云盘同步阻塞进程。
- **第三方站点礼貌限流**：后台批量请求 Pixiv / Wallhaven / Moebooru 接口补全标签时，必须维持 `≥ 350ms` 的单任务礼貌间隔并标记 `isMetadataFetched`，防止触发远端 `429 Too Many Requests` 风控。

---

## 5. 变更交付标准工作流（分级把控：轻量直推 vs Worktree + Issue + PR 闭环）

Agent 需根据变更体量与风险自行合理把控流程粒度：
- **轻量变更（直接提交并推送）**：针对纯文档增补、注释完善、配置微调或仅涉及寥寥数行的简单无风险改动，验证无误后直接在 `main` 提交并执行 `git push` 即可，避免流程过度繁琐。
- **中大型变更（Worktree + Issue + PR 全闭环 SOP）**：针对新特性开发、跨文件逻辑修改、UI 架构调整及重要缺陷修复，须严格按以下 5 步自动化闭环执行：

1. **创建 Issue 立项**
   - 使用 `gh issue create --title "<中文标题>" --body "<背景、方案与验收标准>"` 创建 Issue，获取编号 `<id>`。
2. **创建隔离 Git Worktree 开发**
   - 先在主工作区同步最新 `main`，再在 `.worktrees/` 下创建独立分支与工作树（切勿污染主工作区）：
     ```bash
     git fetch origin && git pull --ff-only || true
     git worktree add ".worktrees/issue-<id>-<slug>" -b "<type>/issue-<id>-<slug>" main
     ```
   - 进入 `.worktrees/issue-<id>-<slug>` 完成编码，遵循局部编辑规范。
3. **验证与发起 Pull Request**
   - 在该 Worktree 内执行第 3 节全套验证（`swift test` 零错误零警告；涉及 UI 改动必跑 `AURAWALL_SNAPSHOT_DIR` 读图核验；涉及插件必跑 `node --check`）。
   - 推送分支并创建关联 Issue 的中文 PR（正文携带 `Closes #<id>`）：
     ```bash
     git push -u origin "<type>/issue-<id>-<slug>"
     gh pr create --base main --head "<type>/issue-<id>-<slug>" --title "<中文标题>" --body "Closes #<id>\n\n## 变更摘要\n..."
     ```
4. **自行解决冲突、合并 PR 与关闭 Issue**
   - 若 PR 存在合并冲突，自行在 Worktree 内执行 `git fetch origin main && git rebase origin/main` 解决冲突，重新运行 `swift test` 验证无误后 `git push --force-with-lease`。
   - 验证通过后直接合并 PR 并确认关联 Issue 已关闭：
     ```bash
     gh pr merge <pr-number> --squash --delete-branch
     gh issue close <id> 2>/dev/null || true
     ```
5. **同步主干并彻底清理 Worktree**
   - 回到主工作区更新 `main`（如有需要重新打包 `./scripts/build_app.sh` 热更新本地应用），并移除临时 Worktree 与残留分支引用：
     ```bash
     git checkout main && git pull --ff-only
     git worktree remove ".worktrees/issue-<id>-<slug>" --force
     git worktree prune
     ```

