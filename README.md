<div align="center">
  <img src="assets/AppLogo.png" alt="AuraWall Logo" width="136" height="136" />
  <h1>AuraWall · 灵境壁纸</h1>
  <p><strong>macOS 原生桌面壁纸管理 · 全网无损原图溯源 · 多维环境感知智能调度引擎</strong></p>
</div>

**AuraWall** 是一款基于纯 macOS 现代原生技术栈（`Swift 6` + `SwiftUI` + `SwiftData` + `Vision` + `CoreImage` + `Network`）打造的高性能桌面壁纸管理、全网原图溯源与多维条件智能调度工具，并配套 **Chromium 网页无损原图采集扩展**。

---

## 核心特性

### 1. 混合无感图库与极致性能架构
- **外部目录原位监听 + 托管图库双模式**：支持基于 macOS `FSEvents` 实时监听本地已有壁纸目录（零双倍磁盘空间占用、增删自动增量同步、子目录自动映射分类，并自动识别跳过 OneDrive / iCloud 仅云端未下载的 `SF_DATALESS` 占位文件）；同时支持拖拽散图或网页下载自动归入托管图库。
- **双级硬件降采样缩略图缓存**：基于 `CGImageSourceCreateThumbnailAtIndex` 硬件一步降采样解码 + 一级线程安全 `NSCache` 同步零闪烁直出 + 二级磁盘缓存，千级 4K/8K 图库高速滚动依然丝滑低内存。
- **后台流式批处理管线**：亚毫秒级元数据指纹去重、多核并发限流分析与批量事务提交，主界面全程满帧响应。

### 2. 纯离线 12 色系聚类、Vision 智能打标与动态画幅联动
- **双层显著性色彩聚类**：离线提取主色调 `#HEX` 与 4 格调色板（点击一键复制），通过宏观色系汇聚投票精准归入 **12 标准色系圆点**，并计算画面 **明暗度（亮色 / 中性 / 暗色）** 与 **冷暖倾向**。
- **端侧 Vision 智能题材分类**：调用 macOS 内置 `VNClassifyImageRequest` 离线识别自然风景、动漫插画、城市建筑、星空夜景、极简抽象、人物肖像、动物植物、科幻赛博等样式分类，零联网、零额外模型体积。
- **动态画幅比例联动**：点击顶部尺寸胶囊（`标准横屏` / `21:9 宽屏` / `竖屏` / `方图`）或左侧对应子目录时，画廊网格卡片与右侧检视预览框会以弹簧动画同步变形至匹配的黄金比例（`16:9` / `21:9` 超宽全景 / `2:3` 修长全身立绘 / `1:1` 方形）。

### 3. 多平台原始命名、画师与官方中文标签自动同步
- **智能文件名推断与溯源**：自动识别本地与网页采集的 **Pixiv**（如 `70695030_p0`、`[UID]原标题-ID`）、**Wallhaven**（`wallhaven-xxxxxx`）、**Konachan / Yande.re** 作品 ID 并生成原网页一键跳转入口。
- **原站元数据自动补全**：点击作品按需秒拉、后台温和限流静默同步**原站原始作品标题、画师/上传者名与原站标签**（Pixiv 开启 `?lang=zh` 优先采用官方中文翻译标签并过滤冗余收藏数后缀），同时对照保留本地原文件名。

### 4. 全网多引擎逆向「搜原图」与高清升级
- **App 内置多级穿透直搜**：对无名网图或二次压缩图生成 25KB 视觉特征，在应用内直接并发检索 **IQDB 八大图站聚合 → Danbooru / Yande.re / Konachan 无损原图接口 → 上游 Pixiv 画师出处**、**Trace.moe 动画番剧帧** 以及可选 **SauceNAO 官方 API**；发现更高清无损原图时支持**一键下载入库**或**一键采纳原始作品名、画师与标签**。
- **五大全球视觉引擎一键浏览器直达**：内置 **Yandex（搜全网 4K/8K 最大尺寸极强）、Google Lens、SauceNAO 网页版、Bing 视觉搜索、TinEye** 快捷卡片，无需手动选文件即可自动上传搜索特征直达浏览器结果页。

### 5. 多维环境感知、优先级规则引擎与多屏氛围渲染
- **实时多维环境感知**：支持组合 **时间段（含跨午夜区间）、系统浅色/深色外观切换、多显示器/带鱼屏连接拓扑、星期与特定纪念日、前台工作焦点应用（内置 3.5s 驻留防抖防闪烁）、实时天气（附模拟测试开关）与电池供电省电策略**。
- **优先级路由与动态智能筛选池**：规则按 `P1, P2...` 从上到下匹配，可直接绑定动态颜色+明暗+样式条件池（新入库匹配壁纸自动纳入轮换），未命中时无缝回退至底部「默认兜底壁纸池」。
- **多屏独立适配与主色氛围留白**：支持多台显示器按横竖画幅独立抽图（自动隔离小尺寸方形头像）；提供原生 **「充满裁剪」** 与 **「适应留白 + 自动提取主色调氛围底色填充」**，完整展示竖幅或 `4:3` 插画不裁切人物主体。

### 6. 顶部菜单栏常驻微交互 + Chromium 原图采集插件
- **菜单栏快捷面板**：平时静默驻留系统右上角状态栏（关闭主窗口自动隐藏 Dock 图标不退后台），直观显示当前命中规则与轮换倒计时，支持一键**换下一张、临时/持续锁定当前壁纸、收藏、在当前规则内屏蔽此图**以及**剪贴板壁纸链接自动嗅探下载**。
- **Chromium 浏览器采集插件**：兼容 Chrome / Arc / Edge / Brave（Manifest V3），在网页大图左上角悬停浮现 **`✦ 收进 AuraWall`** 按钮，直接复用浏览器登录态穿透提取 Pixiv `img-original` 原图（含多 P 作品）、画师与标签直传本地 `127.0.0.1:27182` 服务入库。

### 7. 图片元数据中心、换目录/改名无感复用与可选自建 PostgreSQL 同步服务
- **纯内容指纹解耦锚点**：基于极速分块内容哈希自动记忆每张图片的 AI 标签、手动标签、题材分类、12 色系、原站作品信息以及收藏/屏蔽状态（不改动原图字节，壁纸目录零伴生垃圾文件）。
- **换目录、改文件名或跨电脑直接关联**：本地默认内置持久化元数据记忆库，本机重命名文件、更换图库目录（`.folder` 文件夹标签自动按新目录刷新）或跨电脑导入 `.aurawallmeta.json` 纯数据备份包时，命中内容指纹即毫秒级直接复原，无需重复 AI 识别与原站爬取。
- **可选自部署数据中心（Docker Compose）**：多台电脑协同场景下，可使用仓库内置的 `deploy/docker-compose.yml` 一键部署轻量 Go + PostgreSQL 元数据同步服务端（也支持通过 `DATABASE_URL` 直连现有 PostgreSQL），客户端填入服务端地址与 `API_TOKEN` 即可自动双向增量同步。

---

## 系统架构概览

```mermaid
flowchart TD
    subgraph Collect["采集与入库层"]
        Ext["Chromium 原图采集插件 (MV3)"]
        Clip["剪贴板 / URL 原图解析器"]
        Search["全网逆向搜原图 (IQDB / Danbooru / Yandex / Lens)"]
        Watch["FSEvents 本地目录原位监听"]
    end

    subgraph Core["核心存储与智能分析层 (macOS 原生)"]
        Server["本地 HTTP 接收服务 (127.0.0.1:27182)"]
        Analyzer["双层色彩聚类 (12色系/明暗/冷暖) + Vision 离线样式识别"]
        MetaSync["多平台原始命名与中文标签同步器 (Pixiv / Wallhaven / Moebooru)"]
        Store["SwiftData 元数据库 + 双级硬件降采样缩略图缓存"]
    end

    subgraph Engine["环境感知与多屏调度层"]
        Context["实时环境感知器 (时间 / 深浅色 / 多屏 / 日期 / 前台应用 / 天气电源)"]
        Router["优先级规则裁决器 + 默认兜底池"]
        Applier["NSWorkspace 多屏渲染器 (充满裁剪 / 适应+主色氛围留白)"]
    end

    Ext --> Server
    Clip --> Server
    Search --> Server
    Watch --> Store
    Server --> Store
    Store --> Analyzer
    Store --> MetaSync
    Context --> Router
    Store --> Router
    Router --> Applier
```

---

## 快速开始

### 环境要求
- **操作系统**：`macOS 14.0 (Sonoma)` 及以上（原生支持 Apple Silicon 与 Intel）
- **编译工具**：`Xcode 15.4+` / `Swift 5.10+`（推荐使用最新 Swift 6 工具链）

### 1. 一键编译打包并运行原生 `.app`
```bash
# （可选，首次执行一次）生成家族共享本机持久化代码签名证书，避免重编译后位置/文件夹等 TCC 权限失效
./scripts/setup_local_cert.sh

# 编译 Release 全量优化版、自动签名并同步部署至 /Applications/AuraWall.app（传 INSTALL_TO_APPLICATIONS=0 可仅生成 build/AuraWall.app）
./scripts/build_app.sh

# 启动应用
open /Applications/AuraWall.app
```

### 2. 命令行开发与运行自动化测试
```bash
# 运行核心算法、规则裁决、URL 穿透与本地 HTTP 服务单元测试
swift test
```

### 3. 安装配套 Chromium 浏览器原图采集插件
1. 在 Chrome / Arc / Edge / Brave 地址栏打开 `chrome://extensions/`。
2. 开启右上角 **「开发者模式」**。
3. 点击左上角 **「加载已解压的扩展程序」**，选择本项目根目录下的 `extension` 文件夹（或点击 AuraWall 应用内「网页原图采集」页的「在 Finder 定位插件目录」）。

### 4. 部署跨设备图片元数据中心服务端（可选）
> 若仅在单台电脑使用或通过手动导出 `.aurawallmeta.json` 迁移，无需部署服务端，软件默认使用本地元数据记忆库。

```bash
# 生成随机访问令牌并一键启动 PostgreSQL + AuraWall Metadata Server（默认监听 27185 端口）
export POSTGRES_PASSWORD="请替换为高强度数据库密码"
export API_TOKEN="$(openssl rand -hex 24)"
docker compose -f deploy/docker-compose.yml up -d --build
```
启动后，在客户端 `设置 -> 图库与存储目录 -> 图片元数据中心与跨设备复用` 中开启同步，填入服务端地址与 `API_TOKEN` 即可自动双向增量同步（若你服务器上已有现成 PostgreSQL 实例，也可直接设置 `DATABASE_URL` 直连）。

---

## 工程目录结构

```text
.
├── Package.swift                      # SwiftPM 模块化工程配置
├── README.md                          # 项目总览说明
├── AGENTS.md                          # AI Agent 协作开发与架构规范指南
├── Sources/
│   ├── AuraWallApp/
│   │   └── AuraWallApp.swift          # @main 应用入口、窗口与菜单栏生命周期代理
│   ├── AuraWallCore/                  # 核心业务与 UI 模块
│   │   ├── AppState/                  # AppCoordinator 全局状态协调中枢与元数据中心联动扩展
│   │   ├── Models/                    # 枚举定义、规则条件、SwiftData 实体与跨机元数据协议模型
│   │   ├── Services/                  # 按业务领域分包的核心服务层
│   │   │   ├── AI/                    # 12 色系聚类、Camie-v2 / WD-SwinV2 / Vision 识别与二次元词库
│   │   │   ├── Collector/             # 本地 HTTP 接收服务、多站点凭证校验、原站标签同步与逆向搜原图
│   │   │   ├── Library/               # 混合存储、双级缩略图缓存、FSEvents 监听、三级重复检测与速览
│   │   │   ├── Scheduling/            # 多维环境感知、优先级规则裁决与多屏氛围渲染器
│   │   │   └── Sync/                  # 本地元数据记忆库、离线导入导出与外部数据中心增量同步客户端
│   │   └── Views/                     # Gallery / Rules / Collector / Duplicates / Settings / MenuBar / Theme
│   └── CONNXRuntimeBridge/            # ONNX Runtime C 桥接层
├── Tests/
│   └── AuraWallTests/                 # 核心单元测试、元数据同步测试与多尺寸 UI 渲染快照验证套件
├── server/                            # 可选自部署图片元数据同步服务端 (Go + PostgreSQL)
├── deploy/                            # Docker Compose 一键编排与 .env.example 配置模板
├── extension/                         # Chromium Manifest V3 网页无损原图采集插件
├── assets/                            # 高清 Retina 应用图标 (AppIcon.icns) 与展示徽标 (AppLogo.png)
├── scripts/                           # 一键 Release 打包部署、本机持久化证书初始化与矢量图标生成脚本
└── docs/                              # 需求方案设计与功能验收文档
```

---

## 跨平台演进路线

当前版本专注将 **macOS 原生体验、超低后台内存与端侧硬件加速性能** 做到极致；配套的 `extension/` 插件、本地 `127.0.0.1:27182` 采集服务以及 `server/` 自部署元数据同步协议均已采用平台无关设计，后续扩展其他桌面客户端时可直接无缝接入共享图片元数据与采集生态。
