# 04 · SwiftUI 驾驶舱合成

1. `JakeDriveMetalApp` 建立 `LabModel` 与 `CockpitMediaStore`。`CockpitView` 把当前读数、已选字形、场景活跃状态传给 `VideoCockpitView`。
2. 驾驶舱按安全区尺寸确定横屏或竖屏。`CockpitBackgroundView` 在背景层铺满屏幕，通过 `AVPlayerLayer` 显示循环视频，或用 ImageIO 解码的照片。欧洲视频由方向和车速区间选取。
3. `CockpitForeground` 以内边距和系统安全区布置状态、速度、右下挡位和右上设置按钮。布局先测量状态区域，再给主速度留空间，长状态或大字体超出时可滚动。
4. `CockpitGlyphRun` 从选定样式的图集中绘制车速与挡位。媒体裁剪、静帧和视频切换在背景层完成，HUD 在其上独立合成。照片和视频中已有的车辆轮廓随背景构图显示。

原有 Metal 按 `ac27884` 退出应用目标，历史渲染图和艺术资料见 [DESIGN_MASTER.md](../DESIGN_MASTER.md)。
