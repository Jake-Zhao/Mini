# 工程、运行资源和历史资料

| 位置 | 当前用途 |
| --- | --- |
| `App/` | SwiftUI 驾驶舱、设置、字形、相册导入、AVFoundation 播放和 CoreBluetooth 连接。Info.plist 支持竖屏、左右横屏并登记两款字体。 |
| `Core/` | JakeCore Swift Package 和独立 XCTest。包含遥测、ELM 成帧、OBD 轮询、挡位解码及日志。保留仍有测试的场景数学。 |
| `BundledAssets/{Video,VideoPortrait,Fonts}/` | 当前应用复制的字形、欧洲视频、可选字体和 OFL 通知。AppIcon 在 `App/Assets.xcassets/`。 |
| `JakeDriveMetal.xcodeproj/` | iOS 应用目标、JakeCore 本地依赖和共享 scheme，由 `tools/make_project.py` 生成。 |
| `tools/check_project.py` 与 `tools/check_assets.py` | 工程与打包检查，当前运行资源合同，以及独立的艺术母版验证。 |
| `.github/workflows/build.yml` | Core 与静态合同，通用 iOS 模拟器构建及应用包检查。 |
| `Source/`、`Reference/`、`Review/`、`Config/` | 原始照片、批准图、制作元数据、图层评审、相机标定和旧渲染设计。 |
| `ART_FILES.json`、`DESIGN_MASTER.md`、`DELIVERY_STATUS.md`、`RECOVERY_20261130.md`、`REBUILD_20261201.md`、`PARITY_20261201.md`、`docs/08_ENVIRONMENT_REPAIR.md` | 历史资产清单、设计与交付证据。验收结果只对应记录中的版本与日期。 |

## 退出构建流程的内容

- `ac27884` 已移除 `Renderer/`、`MetalHost.swift` 和原 `Resources/Art`、`Resources/Config` 运行引用。现有资源阶段复制 `BundledAssets` 的三个子目录和 AppIcon。依赖被移除渲染器的 `.github/workflows/publish-companion-art.yml` 自动生成与提交步骤已退役。历史制作脚本及输出样例保留，仍可在临时目录重建。见 [艺术原件说明](../ART_BUNDLE_README.md)。
- 先前随包的 `Pure/` 旧背景、叠层、数字与挡位 PNG、裁剪尺寸清单均已退出应用。恢复证据仍可从历史版本查阅；当前驾驶舱和 HUD 不消费旧贴图。
- `App/Assets.xcassets/PortraitBackground.imageset/` 是 `f4488ed` 时使用的静帧兜底。竖屏现与横屏共用视频或相册路径，兜底为随 `VideoPortrait/` 发布的欧洲视频或同方向静帧。旧静帧目录已从当前资源目录移除，历史版本仍保留原图。
