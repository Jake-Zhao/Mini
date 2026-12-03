# JAKE DRIVE 工程入门

从此工作树开发。`JakeDriveMetal.xcodeproj` 和共享 scheme 沿用现有名称，应用目标是 SwiftUI + AVFoundation。欧洲视频、两款批准字体及许可、AppIcon 都随当前检出提供。

## 离线检查

准备 Python 3.11 或更新版本，以及 Swift 6 工具链。检查读取已检出的运行文件，CI 使用 Python 3.12。

```sh
mini_check_env=$(mktemp -d)
python3 -m venv "$mini_check_env"
. "$mini_check_env/bin/activate"
python3 -m pip install --only-binary=:all: -r tools/requirements-check.txt
python3 tools/check_project.py
python3 tools/check_assets.py
swift test --package-path Core
```

`check_project.py` 检查 App 的 Swift 编译单元、JakeCore 链接、资源复制阶段、Info.plist 和共享 scheme，并逐字节比较工程与生成器。正常检查只读。添加 App 源文件或调整生成器后，由负责工程集成的人运行 `python3 tools/make_project.py`，并一并更新 `project.pbxproj` 和共享 scheme。`python3 tools/make_project.py --check` 可以独立复查生成结果。

`check_assets.py` 校验已随包的 退役贴图未再打包、欧洲视频、批准的两款字体及 OFL、AppIcon。艺术原件有独立的 `python3 tools/check_assets.py --sources-only`；需重新取回原件时见 [艺术母版说明](ART_BUNDLE_README.md)。

## CI 与 SDK 构建

CI 对常规 PR、推送至主分支及手动触发运行离线检查与 Core 测试。macOS 作业用已检入工程构建通用 iOS 模拟器产物，并检查构建后的 `.app` 内文件和 Info.plist。选定具体模拟器时，应用的 Debug 配置使用该目的地的活动架构，与 JakeCore 对齐。在已获准执行 SDK 构建的环境可复现 CI 步骤。

```sh
mini_build_dir=$(mktemp -d)
xcodebuild -project JakeDriveMetal.xcodeproj -scheme JakeDriveMetal \
  -destination 'generic/platform=iOS Simulator' -configuration Debug \
  -derivedDataPath "$mini_build_dir" CODE_SIGNING_ALLOWED=NO build
python3 tools/check_project.py --app-bundle \
  "$mini_build_dir/Build/Products/Debug-iphonesimulator/JakeDriveMetal.app"
```

## 界面与验收

- 新进程默认 **LIVE**。车速、挡位过期后各自显示 `-`，不以 DEMO 或 GPS 填充。仪表中双击任意驾驶画面打开控制台；DEMO 控件只在手动选择后出现。
- 在控制台停车校准固定 HUD，确认玻璃上的镜像和左右方向。校准后从竖屏或横屏单击驾驶舱进入相同的固定画布，再单击回视频驾驶舱；两种画面双击都开控制台。设置页不设「进入 HUD」按钮。
- 横竖屏背景分别保存，可恢复对应方向的欧洲视频；有数据时显示转速、可选油耗。挡位相对速度区固定，文字均在安全区。原位图字形已从运行资源移除，驾驶舱默认 Barlow，可选 Chakra；反射 HUD 使用 Barlow。
- 基础构建不链接高德。个人导航版和基础构建共享驾驶舱、投射及 OBD 逻辑；真实 SDK、Key、地点配置不得加入 Git 或可分享的 OBD 日志。不要把无 SDK、无车况的模拟器当作道路验证。
- CI 的通用模拟器构建和检查只处理文件。运行验收须另获授权，目标须精确匹配 **iPhone 15 Pro** 与获准 UDID。历史交付记录中的设备与命令只描述当时的执行。验收步骤见 [docs/06_ACCEPTANCE.md](docs/06_ACCEPTANCE.md)。
