# 驾驶舱集成导航

`App/IntegratedNavigation.swift` 是驾驶舱入口。根视图持有同一个 `IntegratedNavigationController`，把前台状态与现有 LIVE 状态传给 `update(active:live:)`，并通过 `setControlsVisible(_:)` 同步整张设置页。`IntegratedNavigationSettings()` 从环境读取控制器，可直接放进已有设置路由。驾驶舱和玻璃 HUD 切换时复用同一导航会话。无 SDK 构建显示未链接状态，指引保持为空。

## 独立工程和本地验证

生成器直接引用同一份 `App/`、`Core/`、`Fonts`、`Video` 和 `VideoPortrait`。应用版本、蓝牙说明、已配置的字体和三种屏幕方向来自 `App/Info.plist`，由集成设备配置添加使用期间定位说明。需要 macOS、Xcode 命令行工具、XcodeGen 2.46+ 和 Python 3.11+。

从仓库根运行下列命令。`AMAP_VERIFIED_ROOT` 指向已验证官方 SDK 的目录，见下文。验证脚本总是新建私有临时目录，用空 Key 或脚本内的合成值构建并检查产物。验证过程只编译和链接，不安装、启动或签名，不申请定位，也不发起高德请求。

```sh
swift test --package-path IntegratedNavigation
python3 -I IntegratedNavigation/verify-builds.py --sdk-root "$AMAP_VERIFIED_ROOT"
```

可以省略 `--sdk-root` 来验证无 SDK 的 arm64 模拟器工程。独立生成入口如下。

```sh
NAV_BUILD=$(mktemp -d)
python3 -I IntegratedNavigation/generate-project.py \
  --output "$NAV_BUILD/device" --sdk-root "$AMAP_VERIFIED_ROOT"
python3 -I IntegratedNavigation/generate-project.py --output "$NAV_BUILD/baseline"
python3 -I IntegratedNavigation/generate-project.py --output "$NAV_BUILD/qa" --qa-fixture
```

| 生成工程 | 身份 | 导航实现 |
| --- | --- | --- |
| `MiniIntegratedNavigation.xcodeproj` | `local.mini.navigationlab` | `AMAP_INTEGRATED`，arm64 iOS 设备，沿用已有授权的应用身份 |
| `MiniCockpitBaseline.xcodeproj` | `com.jake.drivemetal` | 普通 facade，arm64 模拟器可编译 |
| `MiniNavigationQA.xcodeproj` | `local.mini.navigationqa` | `NAVIGATION_QA_FIXTURE`，仅模拟器 Debug，固定合成数据 |

QA 可在驾驶舱 LIVE 模式下进入导航，走同意与模拟定位流程后搜索「合成转向站」「合成上午站」或「合成晚上站」。该工程使用独立容器，不链接高德或注入 OBD 数据。QA 产物标注「合成导航测试」。安装或启动需另行执行。

## 私人设备 Debug

所用 iOS Key 必须绑定 `local.mini.navigationlab`。已有 Key 和签名配置由授权人员在本机使用。生成目录位于仓库外或已忽略的 `IntegratedNavigation/LocalOnly/` 内。只在生成的设备工程目录创建 `LocalOnly/Personal.xcconfig`，三个键名如下。通勤预设可选，用户仍需在控制台核对并确认返回的具体地点，也可直接手动输入。

```xcconfig
MINI_AMAP_IOS_KEY =
MINI_COMMUTE_MORNING_QUERY =
MINI_COMMUTE_EVENING_QUERY =
```

设备 Debug 的 `Config/Debug.xcconfig` 才包含该文件。Release 的 Info.plist 没有这三个字段，运行时也没有读取它们的入口。Debug 产物包含注入的本机值，项目、产物和 DerivedData 仅留本机。复现构建请用上文的合成验证入口，避免将私人 Debug 的构建设置、产物或诊断发到共享位置。生成器不读取或复制私人配置文件。

## 官方 SDK 交接

使用 NavigationLab 已验证的 `.sdk/verified` 即可。对从公开代码重建的使用者，版本为 Navi 11.3.300（已内含 3D 地图）、Search 9.8.1 和 Foundation 1.9.5 NO-IDFA。三个官方包解开后，将下列框架和隐私资源按目录结构放在同一处。隐私清单以官方内容原样保存为各自资源包中的 `PrivacyInfo.xcprivacy`，并为每个资源包提供 `CFBundlePackageType=BNDL` 的 Info.plist。生成器引用 SDK 的本机目录，不将 SDK 文件带入仓库。 [导航下载页](https://developer.amap.com/api/ios-navi-sdk/download?type=spa) · [地图与搜索下载页](https://lbs.amap.com/api/ios-sdk/download/) · [官方隐私清单](https://lbs.amap.com/news/ios_pri)

```text
<verified-root>/
  AMapFoundationKit.framework/
  AMapNaviKit.framework/
    AMap.bundle/
    AMapNavi.bundle/
  AMapSearchKit.framework/
    AMapSearch.bundle/
  AMapFoundationKit-NO-IDFAPrivacy.bundle/PrivacyInfo.xcprivacy
  AMapNaviKitPrivacy.bundle/PrivacyInfo.xcprivacy
  AMapSearchKitPrivacy.bundle/PrivacyInfo.xcprivacy
  MAMapKitPrivacy.bundle/PrivacyInfo.xcprivacy
```

以下 SHA-256 来自 NavigationLab 审核过的官方归档，可用来核对同一批下载内容。

| 官方归档 | SHA-256 |
| --- | --- |
| [AMap_iOS_Navi_Lib_V11.3.300.zip](https://a.amap.com/lbs/static/zip/AMap_iOS_Navi_Lib_V11.3.300.zip) | `819f734826cf8b37686cd594919fa7abf5ca7a457d86eb0a532b22253c90db97` |
| [AMap_iOS_Search_Lib_V9.8.1.zip](https://a.amap.com/lbs/static/zip/AMap_iOS_Search_Lib_V9.8.1.zip) | `d11e0b418319c74abf5228611f678b58130eac791e267d6d6e3e7ec9f41b2007` |
| [AMap_iOS_Foundation_NO_IDFA_Lib_V1.9.5.zip](https://a.amap.com/lbs/static/zip/AMap_iOS_Foundation_NO_IDFA_Lib_V1.9.5.zip) | `6800a9d47225e3be49fcc2efec7f343acd529fa10a4a05945d04ca3638dd5835` |
| [AMapNaviKit.xcprivacy.zip](https://a.amap.com/lbs/static/zip/AMapNaviKit.xcprivacy.zip) | `16ed40f7fbf982ebc1302ecf858650575a659ba0c6ec18197a3472343266edd2` |
| [AMapSearchKit.xcprivacy.zip](https://a.amap.com/lbs/static/zip/AMapSearchKit.xcprivacy.zip) | `abbd5a0fa0ca13c2f2b9e247b549a03a55b66e5e8cade345f797c63ab99c24c3` |
| [AMapFoundationKit-NO-IDFA.xcprivacy.zip](https://a.amap.com/lbs/static/zip/AMapFoundationKit-NO-IDFA.xcprivacy.zip) | `45d16718a40cc00d6845a6b8e2d98ec6793bf16df57cca75eac838dec6d15f6c` |
| [MAMapKit.xcprivacy.zip](https://a.amap.com/lbs/static/zip/MAMapKit.xcprivacy.zip) | `8aa5fca95c086677b540686504b1ade4d1a84eebb000c9ff036c5595c584e0e0` |

## 运行与回调边界

- 驾驶舱处于前台和 LIVE，且用户同意此版本说明时才允许用高德。文字搜索和确认是两步，确认地点或 GPS 启动还需要使用期间的精确定位。手动目的地查询限制在上海。只有 SDK 的 GPS 启动回调才能打开指引门控。切到 DEMO、失去前台、撤回同意或失去精确定位会结束导航。
- 智能通勤需要两处地点都已确认并明确开启。上海时间工作日默认 08:30–09:30 和 17:30–20:30，结束时刻不含。日期例外由用户设置。控制台打开时不自动发起。每次前台访问最多尝试一次，同一日期和时段跨进程也只尝试一次。先写本地尝试记录，再发起算路。
- 转向和本段距离读取同一个 `updateNaviInfo:` 帧。当前接收器、路线 UID、段与 link，以及匹配到该路线的近期 GPS 定位必须一致。无标签的车道、路段限速和摄像头回调需要同一段和 link 的前后样本共同确认，跨界或 SDK 顺序无法确认时会缺项。车道只接受已有白刃图形所支持的直行、左转、右转及相应组合，歧义或不匹配撤下整条。
- 路段限速单独取 `onUpdateNaviSpeedLimitSection:`。单点测速从 `updateCameraInfos:` 读取 `cameraSpeed` 和正向剩余距离，必须唯一匹配当前路线的固定测速项。通过、过期、丢失定位或重算时撤下显示。同一会话的识别码仅为随机 UUID，驾驶舱收到的快照不含坐标、POI、搜索词或 GPS 速度。车速仍由 OBD 提供。
- 通勤和同意记录放在本应用容器内，使用完全文件保护且排除备份。集成版使用独立于导航实验的本地记录和同意版本。应用无查询词、POI、坐标、原始回调或 Key 的日志输出。

编译、静态链接与合成数据检查只覆盖合同。真实鉴权、真实路况下的 SDK 帧顺序、地点搜索和界面可读性仍需在获准使用的环境验收。 [高德导航数据文档](https://lbs.amap.com/api/ios-navi-sdk/guide/navigation-map/navi-info)
