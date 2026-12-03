# 01 · 运行资源与艺术原件

当前 Xcode 目标复制 `BundledAssets` 中明确列出的三个目录，并编译 AppIcon 资源目录。

| 应用内路径 | 内容与消费者 |
| --- | --- |
| `Video/` | 横屏欧洲 `bg_eu_idle.mp4`、`bg_eu_rush.mp4` 和静帧 `bg_eu_still.jpg`。 |
| `VideoPortrait/` | 竖屏欧洲 `portrait_bg_eu.mp4` 和静帧 `portrait_bg_eu_still.jpg`，显示比例 9:16。 |
| `Fonts/` | 用户批准的 Barlow Condensed SemiBold、Chakra Petch SemiBold、对应原始 SIL OFL 1.1 与来源说明。`App/Info.plist` 声明两个 TTF。 |
| `App/Assets.xcassets` | iPhone 和商店 AppIcon，构建直接使用检出的 PNG。 |

`tools/check_assets.py` 默认检查上表资源的完整性，读取 PNG 像素与尺寸、解码全部视频帧、检查静帧与视频的比例、核对字体与许可的 SHA-256。工程与 `.app` 的检查验证资源的实际复制位置和内容。相册自选媒体由系统选择器导入应用私有存储，和构建时的资源分开。导入时保留已选背景直至新文件确认可用。自选背景播放失败时，应用为该方向显示欧洲预设并保留原文件。

## 独立艺术档案

`Reference/APPROVED.png`、`Source/Vehicle/car_master.png` 和 `rear_original.png` 保留为原始艺术资料。`tools/check_assets.py --sources-only` 检查三张图片的原始哈希、尺寸和车身母版透明度。照片与字体权利记录见 [SOURCE_RIGHTS.md](../SOURCE_RIGHTS.md)。

历史 Metal 艺术制作可用 `tools/build_assets.py` 从批准图重建同镜头 `car_cruise`、`car_brake` 与轮胎接地点配套层，并输出 PNG/JTX。批准图的车身裁剪为 `[1330,470,1740,730]`，两个轮胎接点为 `(1398,659)` 和 `(1532,675)`。这些是单镜头照片代理的标定与作者设定，包含线性预乘纹理要求。制作时保持完整轮廓和两态 Alpha，尾灯之外像素保持一致。生成与离线核验留在临时目录中的检出，详见 [Source/Vehicle/README.md](../Source/Vehicle/README.md)。
