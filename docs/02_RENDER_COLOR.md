# 02 · 色彩和透明合成

欧洲循环的光照、道路反光、车辆姿态与天气来自视频素材。自选背景由 AVFoundation 或 ImageIO 读取。评审车辆时保留完整车身轮廓，直接检查取景裁剪、明暗与画面细节。

旧位图字形已退役。驾驶舱的 `CockpitGlyphAtlas` 对所选字体进行栅格化，使用 linear sRGB 和 premultiplied alpha 建立图集，SwiftUI `Canvas` 使用 `.linear` 绘制。车速与挡位在背景之上单独合成，避免对字形再乘 Alpha、再做 Gamma 或应用背景后期。

Metal 时代 RGBA16F 中间目标、BGRA8Unorm_sRGB 输出与手工镜头参数属于保留的美术制作档案。镜头参数是作者设定，程序化道路与墙面也保留其制作来源。历史处理顺序见 [DESIGN_MASTER.md](../DESIGN_MASTER.md)。
