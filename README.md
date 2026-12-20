<div align="center">
  <img src="artifacts/icons/AppIcon_1024.png" width="112" alt="PaddleOCR for macOS icon">
  <h1>PaddleOCR for macOS</h1>
  <p><strong>在 Apple Silicon Mac 本地完成 PDF / 图片解析与整书扫描。</strong><br>
  原生 SwiftUI 界面，私有 Python + MLX 运行时，文档不上传。</p>
</div>

<div align="center">
  <img alt="CI" src="https://github.com/m0ba/PaddleOCR-macOS/actions/workflows/ci.yml/badge.svg">
  <img alt="Release" src="https://github.com/m0ba/PaddleOCR-macOS/actions/workflows/release.yml/badge.svg">
  <img alt="Version" src="https://img.shields.io/github/v/release/m0ba/PaddleOCR-macOS?display_name=tag">
  <img alt="License" src="https://img.shields.io/badge/license-MIT-blue.svg">
  <img alt="Language" src="https://img.shields.io/badge/language-Swift%20%2B%20Python-orange.svg">
  <img alt="macOS" src="https://img.shields.io/badge/macOS-14%2B-black.svg">
</div>

## 目录

- [项目介绍](#项目介绍)
- [功能亮点](#功能亮点)
- [系统要求](#系统要求)
- [安装与模型下载](#安装与模型下载)
- [使用说明](#使用说明)
- [模型方案](#模型方案)
- [配置与数据目录](#配置与数据目录)
- [构建与自动化](#构建与自动化)
- [项目结构](#项目结构)
- [更新日志](#更新日志)
- [贡献](#贡献)
- [许可证](#许可证)

## 项目介绍

PaddleOCR for macOS 是一个面向 Apple Silicon 的本地文档解析应用。它把 **PaddleOCR-VL 1.8 / 1.6**、版面分析、文档后处理与 **MLX-VLM** 封装在一个紧凑的原生 macOS 应用里，适合个人和小团队离线处理 PDF、图片、拍照文档和整本书籍。

- 所有推理都在本机执行，文档不会上传。
- 模型按需下载，不在应用包中内置，也不会自动启动。
- 单文件解析、摄像头拍照、整书扫描共用同一套本地识别队列。
- 当前版本：**v1.5.3**，完整更新见 [CHANGELOG.md](CHANGELOG.md)。

> [!IMPORTANT]
> 仅支持 Apple Silicon（M1 / M2 / M3 / M4）和 macOS 14+；Intel Mac 不支持 MLX 推理。

## 功能亮点

| 模块 | 能力 |
| --- | --- |
| 本地解析 | 支持 PDF、PNG、JPG、WEBP、TIFF、BMP；输出 Markdown、自包含 HTML、Word（`.docx`）和 PDF |
| 模型方案 | PaddleOCR-VL 1.8 8-bit / 4-bit、PaddleOCR-VL 1.6 4-bit；共享版面与后处理组件 |
| 摄像头拍照 | 内置 / USB / 连续互通 / 桌上视角 / 虚拟摄像头，支持 HLS、HTTP MP4 和本地视频流 |
| 整书扫描 | 四角透视校正、连续拍下一页、排队识别、单页重拍替换、缺页补拍、历史与整书导出 |
| 内容编辑 | 普通结果、整书文档和整书页面均可编辑 Markdown，保存后同步预览与导出 |
| 崩溃恢复 | 整书临时裁剪页图与解析状态原子落盘；强退后重新打开可继续解析 |
| 隐私清理 | 模型、历史、缓存、日志与输出集中在单一数据目录，卸载器统一清理 |
| 小米摄像头 | 针对 MiCamera 扩展的首帧缓冲与直接帧绘制修复，支持真实后置帧显示 |

> [!NOTE]
> 整书扫描的原始相机帧不落盘。只有尚未完成的裁剪页图会暂存在 `books/<会话>/queue`，解析成功后立即删除。

## 系统要求

- Apple Silicon Mac（M1 / M2 / M3 / M4）
- macOS 14 Sonoma 或更高
- 推荐 16 GB 统一内存；解析时模型默认不自动启动
- 可用磁盘空间：模型约 0.7–1.3 GB + 应用运行时约 1.8 GB

## 安装与模型下载

### 从 Release 安装

1. 打开 [GitHub Releases](https://github.com/m0ba/PaddleOCR-macOS/releases/latest)。
2. 下载 `PaddleOCR-x.y.z.dmg` 和 `SHA256SUMS.txt`，可先校验 SHA-256。
3. 打开 DMG，把 **PaddleOCR.app** 拖到 `Applications`。
4. 首次打开若提示未签名，右键应用 → **打开**（当前构建为 ad-hoc 签名，公开分发前可替换为 Developer ID + notarization）。

### 下载模型

1. 打开应用 → 顶部页签选择 **模型**。
2. 选择下载源：
   - 国内源：ModelScope + 百度 BOS
   - 海外源：Hugging Face
3. 选择模型方案并点击 **下载并使用**。
4. 回到 **工作台**，手动打开顶部“本地模型”开关。模型启动完成后即可解析。

<details>
<summary>模型下载与启动说明</summary>

- 模型默认关闭，不会在应用启动时自动预热。
- 模型页支持逐组件查看已安装状态与占用空间。
- 删除模型组件后，依赖该组件的方案需要重新下载。
- 运行日志位于数据目录的 `logs/`。

</details>

## 使用说明

### 上传文件

1. 工作台点击 **上传文件**，拖入或选择 PDF / 图片。
2. 选择“精准解析 / 极速 OCR”，按需打开形变、图表、印章或跨页选项。
3. 点击居中 **开始解析**。
4. 完成后打开可移动的 **识别结果** 窗口，可复制、编辑、导出 Markdown / HTML / Word / PDF。

### 摄像头拍照

1. 点击工作台右侧 **摄像头拍照**。
2. 每次打开先显示 **开启摄像头 / 启用摄像头** 占位画面；点击后才调用摄像头（每次都是）。
3. 选择设备、实时取景、点击快门并调整识别范围。
4. 点击 **解析**，结果进入本地识别流程。

支持 HLS（`.m3u8`）、支持 Range 的 HTTP/HTTPS MP4、本地视频文件，以及内置、USB、连续互通、桌上视角和虚拟摄像头。

### 整书扫描

1. 工作台点击 **整书扫描**；第一次使用先点击 **启用摄像头**。
2. 拖动四角贴合书页边缘，必要时移动整个识别框；点击 **按此范围开始扫描**。
3. 之后每翻一页点击 **拍下一页**（空格键）。
4. 右侧顶部切换 **精准解析 / 极速 OCR**，切换只影响后续新拍页面。
5. 解析完成后可对任意页面 **重拍替换**，或通过页面菜单 **在后面补拍一页** 补缺页。
6. 有页面仍在排队时，点击 **完成整书** 会停止摄像头但不关闭扫描窗口，剩余页面在后台继续；完成后自动打开整书文档。
7. 左侧“解析内容”栏显示模型状态与 `已拍 N · 已解析 N · 排队 N`。

### 编辑与导出

- **编辑**：普通识别结果、整书文档逐页编辑器、整书页面卡片均提供 Markdown 编辑。
- **导出**：`编辑 / 复制 / Word / PDF / 显示文件 / 新任务 / 导出`；“导出”固定在结果栏最右侧。
- **整书历史**：工作台“整书扫描”卡片右侧 **历史** 按钮进入，可继续、查看、重命名、Finder 显示或删除整本。

> [!TIP]
> 纯文字通知、文章或快速预览可选用 **极速 OCR**；包含表格、公式、图片、印章或复杂版面时使用 **精准解析**。

## 模型方案

| 方案 | VLM | 版面 / 后处理 | 体积 | 适用场景 |
| --- | --- | --- | --- | --- |
| PaddleOCR-VL-1.8 · 8-bit | VL-1.8 0.9B 8-bit | PP-DocLayoutV4 + postprocess | 约 1.25 GB | 精度优先，正式文档推荐 |
| PaddleOCR-VL-1.8 · 4-bit | VL-1.8 0.9B 4-bit | 共享布局 / 后处理 | 约 0.7 GB VLM | 速度优先，日常文档/整书扫描 |
| PaddleOCR-VL-1.6 · 4-bit | VL-1.6 0.9B 4-bit | PP-DocLayoutV3 | 约 0.7 GB VLM | 旧版兼容 |

> [!WARNING]
> 4-bit 在纯文本/表格上稳定，但公式 LaTeX 与密集换行可能与 8-bit 有轻微差异。

## 配置与数据目录

### 数据目录

```text
~/Library/Application Support/PaddleOCR/
├── models/          # 已下载的模型组件
├── books/           # 整书扫描会话、页面结果与 book.md
├── outputs/         # 文档解析结果
├── temp/            # 待处理抓拍和临时文件
├── logs/            # 本地 helper / MLX 日志
└── config.json      # 下载源与当前模型方案
```

应用也支持测试/便携环境覆盖：

| 环境变量 | 作用 |
| --- | --- |
| `PADDLEOCR_DATA_ROOT` | 覆盖数据目录 |
| `PADDLEOCR_HELPER_DIR` | 覆盖 helper 脚本目录 |
| `PADDLEOCR_DOC_PYTHON` | 覆盖文档 Python 运行时 |
| `PADDLEOCR_MLX_PYTHON` | 覆盖 MLX Python 运行时 |
| `PADDLEOCR_VERSION` | 覆盖构建版本号 |
| `PADDLEOCR_OUTPUT_DIR` | 构建完成后额外复制 DMG 的目标目录 |

### 内部自动化协议

`helper/orchestrator.py` 使用逐行 JSON 协议与 Swift 应用通信，主要命令如下：

| 命令 | 作用 |
| --- | --- |
| `status` | 读取模型、配置、空间和运行时状态 |
| `download` | 从 ModelScope / Hugging Face 下载模型组件 |
| `prepare` | 启动 MLX-VLM 服务并预热推理管线 |
| `process` | 解析单个文件或整书裁剪页 |
| `cancel` | 取消当前下载或识别任务 |
| `stop_model` | 停止模型服务并释放内存 |
| `clear_temp` | 清理临时文件 |
| `delete_component` | 删除单个模型组件 |
| `shutdown` | 退出 helper 并释放进程 |

## 构建与自动化

### GitHub Actions 自动发布

仓库包含两条 workflow：

- **CI**（`.github/workflows/ci.yml`）：在 macOS 15 arm64 上执行 Swift release 构建、Python 语法检查和 manifest 校验。
- **Release**（`.github/workflows/release.yml`）：推送 `main` 或推送 `v*` tag 时自动准备工作运行时、构建 DMG、校验签名与挂载、上传 Release 资产并附带更新说明。

发布规则：

1. `VERSION` 是版本号唯一来源，例如 `1.5.3`。
2. 修改代码并把版本更新写入 `VERSION` 与 `CHANGELOG.md` 后推送到 `main`。
3. Action 自动构建 `dist/PaddleOCR-<VERSION>.dmg`，创建或更新 `v<VERSION>` Release。
4. Release 资产包含 DMG、`SHA256SUMS.txt` 和 `INSTALL.txt`，正文从 `CHANGELOG.md` 对应版本段落提取。

当前工作流使用 `GITHUB_TOKEN`（权限 `contents: write`），无需额外配置 Secret。若未来使用 Developer ID 签名，可再添加 Apple 证书相关 Secrets。

```bash
# 本地发布前检查
swift build -c release --package-path swift
```

### 从源码构建

> [!NOTE]
> `runtime/` 不提交到 Git 仓库。CI 和本地构建都通过 `scripts/prepare_runtime.sh` 使用 `uv` 创建隔离 Python 运行时。

```bash
git clone https://github.com/m0ba/PaddleOCR-macOS.git
cd PaddleOCR-macOS

# 1. 准备私有 Python 运行时（首次会下载并安装 PaddleOCR / MLX-VLM）
scripts/prepare_runtime.sh

# 2. 构建 Swift release、应用包和 DMG
python3 scripts/build_app.py

# 3. 校验 manifest、应用签名、运行时 import、DMG 挂载与哈希
python3 scripts/validate_bundle.py
```

构建产物：

```text
build/PaddleOCR.app
build/卸载 PaddleOCR.app
dist/PaddleOCR-<VERSION>.dmg
```

### 本地环境变量

```bash
# 不复制到本机其他目录，只保留 dist/
python3 scripts/build_app.py

# 指定额外的输出目录
PADDLEOCR_OUTPUT_DIR=/tmp/paddle-release python3 scripts/build_app.py
```

## 项目结构

```text
.
├── swift/                         # 原生 macOS SwiftUI / AppKit 应用
│   └── Sources/PaddleOCRMac/      # 工作台、模型、设置、摄像头、结果、整书扫描
├── helper/
│   ├── orchestrator.py            # 本地推理与下载调度
│   ├── downloader.py              # 模型下载/校验/续传
│   ├── doc_render.py              # Markdown → 自包含 HTML
│   ├── doc_export.py              # Markdown → Word / PDF / HTML
│   └── manifest.json              # 模型来源、体积与 SHA-256
├── scripts/
│   ├── prepare_runtime.sh         # 创建 Python-doc / Python-mlx 运行时
│   ├── requirements-doc.txt       # 文档运行时依赖锁定
│   ├── requirements-mlx.txt       # MLX 运行时依赖锁定
│   ├── build_app.py               # 构建 .app / DMG
│   ├── validate_bundle.py         # 完整包校验
│   └── extract_changelog.py       # 提取 Release Notes
├── packaging/安装说明.txt          # DMG 内的安装说明
├── artifacts/icons/               # 应用与卸载器图标
├── VERSION                        # 当前发布版本
├── CHANGELOG.md
├── LICENSE
└── NOTICE.md
```

### 架构概览

<!-- Experimental: if rendering fails, preview on GitHub -->
```mermaid
graph TD
    UI[SwiftUI / AppKit UI] --> State[AppState / BookScanManager]
    State --> Orchestrator[helper/orchestrator.py]
    Orchestrator --> DocRuntime[Python-doc: PaddleOCR-VL + PaddleX]
    Orchestrator --> MLXRuntime[Python-mlx: MLX-VLM server]
    Orchestrator --> Storage[Application Support/PaddleOCR]
    State --> Camera[AVFoundation Camera / MiCamera]
    Camera --> Crop[Core Image Perspective Crop]
    Crop --> Storage
```

## 更新日志

完整版本记录见 [CHANGELOG.md](CHANGELOG.md)。最新版本 **v1.5.3** 修复了小米 MiCamera 首帧丢失与整书取景黑屏，并加入首帧缓存读取与取景视图提前创建。

## 贡献

欢迎提交 Issue 或 Pull Request：

- [ ] 提交前先搜索是否已有相同 Issue
- [ ] Fork 仓库并从 `main` 创建分支
- [ ] 保持 UI 文案和界面紧凑风格
- [ ] 提供 macOS 版本、摄像头/模型方案和复现步骤
- [ ] 确保 `swift build -c release` 与 `python3 scripts/validate_bundle.py` 通过

## 许可证

本项目自身 Swift/AppKit 源码和构建脚本采用 [MIT License](LICENSE)。第三方运行时、模型与库的许可证见 [NOTICE.md](NOTICE.md)，模型文件不随仓库分发。
