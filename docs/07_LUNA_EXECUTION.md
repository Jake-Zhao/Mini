# 07 · 开发与交付顺序

1. 以当前工作树和工程入门为准，先运行离线检查与 Core 测试。切换 App 源文件或资源组后，集中更新生成的 `.pbxproj` 和共享 scheme。见 [START_HERE.md](../START_HERE.md)。
2. CI 对通用 iOS 模拟器目标编译 SwiftUI + AVFoundation 应用，并验证构建产物的资源与 Info.plist。
3. 如获准执行运行验收，先核对精确 `iPhone 15 Pro` 与获准 UDID，再按横屏、竖屏和字体矩阵取证。实体设备和实车 LIVE 验收单独授权。见 [06_ACCEPTANCE.md](06_ACCEPTANCE.md)。
4. 分别列出已执行的静态、构建、画面及实车结果，附相应证据和未执行项。历史审美基准与交付记录保留在原处。
