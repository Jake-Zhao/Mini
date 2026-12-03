# 车辆母版与历史接地标定

`rear_original.png` 为 676×451 的用户提供照片，`car_master.png` 为 2172×724 的透明车辆母版。`Reference/APPROVED.png` 为 1774×887 的批准场景。三张图按原始字节保留。照片及其中标识的用途边界见 [SOURCE_RIGHTS.md](../../SOURCE_RIGHTS.md)。

| 原件 | SHA-256 |
| --- | --- |
| `car_master.png` | `ca8006f4efe1ab3a0f40a4a72a7161eb0ef1744374dc2589756f6dc32aabc9ee` |
| `rear_original.png` | `0377d987c9a3c66ed1b040e5b60ed96affcc4edaf8c650303698aa1c59e723d5` |
| `Reference/APPROVED.png` | `da8498daf0c5effce4c5654e34cec7de95c4b85af62f8a7eb25af608c276deed` |

在仓库根目录运行 `python3 tools/check_assets.py --sources-only` 验证母版。恢复缺失原件的方法见 [ART_BUNDLE_README.md](../../ART_BUNDLE_README.md)。当前驾驶舱直接播放随应用发布的媒体。

## 历史单镜头资产制作

`registration.json` 记录独立车辆母版，`runtime_registration.json` 记录历史隧道场景中的车辆。历史工具 `build_grounded_vehicle.py` 从批准图裁剪 `[1330,470,1740,730]`，生成 `1230×780` 的透明车身与同地点湿地层。车轮接地点为 `(1398,659)` 和 `(1532,675)`。`build_companion_states.py` 按同一轮廓生成普通和制动尾灯、尾灯发光与辉光。两个车身的 Alpha、镜头和全部非尾灯像素一致。

如需复查旧艺术制作，在临时目录中的副本运行以下步骤。生成器会写历史 `Resources/`、`Source` 中的生成元数据和 `Review/` 中的评审图。

```sh
python3 -m pip install -r tools/requirements.txt
python3 tools/build_assets.py
python3 tools/check_assets.py --legacy-art
python3 tools/build_vehicle_review.py
```

`--legacy-art` 验证 JTX 的尺寸与预乘透明度、车辆两态注册、喷溅和历史图集。当前工程和 CI 构建直接使用随包资源。历史车辆模型参数与运行边界见 [docs/01_ASSETS.md](../../docs/01_ASSETS.md)。
