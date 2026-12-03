# JAKE DRIVE · 白刃驾驶舱

iPhone 直读驾驶舱和前挡反射 HUD 共用同一份实车车速与挡位。App 启动时使用 **LIVE**。蓝牙断开、读数无效或过期时，相应的车速或挡位显示横线。**DEMO** 由用户在控制台手动开启。

## 驾驶舱与前挡 HUD

- 竖屏车速位于画面上部，挡位锚定在车速区域右下方。车速从一位变到三位时，挡位仍在原位。左上的转速只显示有效、未过期的 LIVE 读数。
- 右上瞬时油耗的单位为 `L/100 km`。提供车速的 ECU 须通过能力查询声明支持 `015E`，并返回有效的燃油流量。同一 LIVE 会话、同一 ECU 的车速和流量各自在 1.5 秒有效期内，车速至少为 10 km/h，且换算结果有效，才显示油耗。其余情况留空。
- 完成校准后，在驾驶舱单击仪表进入固定横向 HUD，投射中单击返回驾驶舱。竖屏和横屏共用同一幅按手机摆向旋转和镜像的画布。进入投射时卸下背景媒体，黑底显示白刃主仪以及有数据的导航提示。切换显示时，正在进行的导航继续运行。
- 双击驾驶舱或 HUD 打开「驾驶舱控制台」，连接状态与设备操作都在这里。投射需要 iPhone 内建主屏处于前台且系统允许高亮。失去焦点或打开控制台时解除高亮，回来后需再次主动进入 HUD。
- 首次使用请停车。可从控制台进入「HUD 校准」，也可按 LIVE 首次单击的提示进入。将手机横向平放并固定，按车辆朝前的左右选择听筒所在短边的朝向，调节镜像，直到能从驾驶位在玻璃上正读示例 `27` 和 `D3`，且 ▲ 在左上、○ 在右下，再保存。换车、改变摆向或位置时重新确认。

## 控制台设置

- **数据来源与 OBD。** 在 LIVE 查看连接状态，手动扫描、选择、重新选择或解除绑定。绑定后自动连接该适配器。DEMO 提供车速和挡位预设、未知车速和 40 秒行驶序列。
- **DEMO 模拟导航。** DEMO 下「模拟导航」默认开启，HUD 显示一条合成路线，依次是右转、靠左、左转、掉头、环岛、直行和靠右，带车道、路段限速和测速点。路线按模拟车速以米/秒推进，停车或车速未知时不动，控制台打开时暂停，可从起点重播。模拟车速超过测速限值时，HUD 车速按实车规则闪红。DEMO 投射在车速下方标注 `DEMO`，不调用高德，不使用定位。模拟测速点只和 DEMO 车速配对，LIVE 车速不会触发模拟警示，DEMO 车速也不会触发真实测速点。
- **背景与字形。** 横屏和竖屏各自使用欧洲默认背景，或从相册选择一张照片或一段视频。导入期间保留原背景，导入失败时也保留原选择。两种方向均可分别恢复默认。驾驶舱默认使用 Barlow Condensed SemiBold，可选 Chakra Petch SemiBold。每款字形的速度和挡位共用图集，HUD 固定使用 Barlow Condensed SemiBold。[字体及许可](BundledAssets/Fonts/README.md)
- **日志。** 「管理与分享 OBD 日志」显示总占用、分卷大小和写入状态。每卷上限 4 MiB。详情最多预览末尾 64 KiB，可主动分享完整分卷。向左滑动旧分卷并确认即可删除，正在写入的分卷保留。公开复现使用仓库里的合成数据。

## 地址导航与智能通勤

停车时双击打开控制台，进入「导航」下的「输入目的地」。在 LIVE 下阅读并同意「高德 SDK 隐私说明」后可搜索。将「搜索用途」选为「本次导航」，输入地点、建筑名或楼号，搜索范围为上海。选择结果并核对名称、地址与楼号。含明确楼号的输入须匹配具体楼栋，系统会拦截父级园区、楼号不符和难以区分的同名结果。授予 iOS「使用期间」的精确定位后，即可点「开始 GPS 导航」。可从同一页面取消导航。切换到 DEMO、离开前台、撤回同意或失去精确定位时，App 会结束导航。

HUD 在 GPS 导航和路线数据都有效时显示当前方向、本段剩余距离、与路线匹配的推荐车道和当前路段限速。缺失或失效的字段留空。当前路线前方有已确认的测速点，且新鲜 LIVE OBD 车速超过该点限值时，HUD 车速变色提示减速。路段限速只来自当前路段数据。

「智能通勤」默认关闭。在「搜索用途」分别选择「上午通勤」和「晚上通勤」，搜索、核对并点击「确认通勤地点」，然后手动开启。按 `Asia/Shanghai` 计算，周一至周五默认是工作日。可在「日期例外（上海）」把具体日期设为工作日或休息日，以覆盖补班和节假日。上午窗口为 **08:30–09:30**，晚上为 **17:30–20:30**，含起点、不含终点。

App 在前台、LIVE、导航空闲、控制台关闭，且定位与授权有效时才会尝试。每次前台停留最多自动尝试一次，每个上海日期与时段的尝试记录写入本机，重开 App 后仍有效。手动开始或取消导航时，当期窗口也会记为已用。通勤地点和同意记录保存在本机受保护的应用目录。「忘记通勤地点」会清除已确认地点并关闭智能通勤。

## 公开复现与验证

从仓库根目录运行。工程、资源和 OBD 检查沿用 Python 3.12 和 Swift 6。导航合同测试在 macOS 上运行，使用合成地点与时间，可在任意时区复现。

```sh
python3 -m venv .build/readme-venv
. .build/readme-venv/bin/activate
python3 -m pip install --only-binary=:all: -r tools/requirements-check.txt
python3 tools/check_project.py
python3 tools/check_assets.py
swift test --package-path Core
TZ=UTC swift test --package-path IntegratedNavigation
```

### 基础驾驶舱

默认 `JakeDriveMetal.xcodeproj` 构建基础驾驶舱，导航入口显示 SDK 不可用。基础构建可用 macOS 上的 Xcode 和 iOS 模拟器 SDK 复现，通用模拟器产物无需 Apple 签名、个人地点或高德凭据。

```sh
xcodebuild -project JakeDriveMetal.xcodeproj -scheme JakeDriveMetal \
  -destination 'generic/platform=iOS Simulator' -configuration Debug \
  -derivedDataPath .build/readme-ios CODE_SIGNING_ALLOWED=NO build
python3 tools/check_project.py --app-bundle \
  .build/readme-ios/Build/Products/Debug-iphonesimulator/JakeDriveMetal.app
```

运行基础模拟器应用时，首次 LIVE 应显示未知车速与挡位。从控制台手动切到 DEMO，依次选 `0`、`88`、`128`，横竖屏各核对一次挡位位置。也可用仓库内的合成用例检查失效读数、楼号匹配和上海时段边界。

### 合成导航模拟器

在有 Xcode、iOS 模拟器 SDK 和 XcodeGen 2.46+ 的 macOS 上，运行下列检查可构建并核对无签名的 arm64 基础版和合成导航版。两者都可以用公开检出复现，无需高德 SDK、Key 或个人地点。

```sh
python3 -I IntegratedNavigation/verify-builds.py
```

要在模拟器上手动验证，先生成独立 Debug 工程。

```sh
python3 -I IntegratedNavigation/generate-project.py --qa-fixture \
  --output IntegratedNavigation/LocalOnly/qa
```

打开 `IntegratedNavigation/LocalOnly/qa/MiniNavigationQA.xcodeproj`，在 iOS 模拟器里运行同名 scheme。保持 LIVE，完成测试用的隐私同意和定位步骤，用「合成转向站」验证搜索、选择、开始和取消。保存 HUD 校准示例后，单击进入 HUD，核对右转、剩余距离、推荐车道和路段限速。此用例的车速与挡位仍取决于 LIVE 读数。

### 真实导航设备构建

在具备授权的本机准备高德 iOS 导航 11.3.300、搜索 9.8.1、Foundation 1.9.5 NO-IDFA 及配套资源包。以下命令以 `IntegratedNavigation/.sdk/verified` 为 SDK 目录示例。[官方归档、校验值及目录结构](IntegratedNavigation/README.md#官方-sdk-交接)

```sh
python3 -I IntegratedNavigation/generate-project.py \
  --sdk-root IntegratedNavigation/.sdk/verified \
  --output IntegratedNavigation/LocalOnly/device
```

在生成工程目录下的 `LocalOnly/Personal.xcconfig` 中设置 `MINI_AMAP_IOS_KEY`，使用与该工程 Bundle ID 匹配的高德 iOS Key。可选的 `MINI_COMMUTE_MORNING_QUERY` 和 `MINI_COMMUTE_EVENING_QUERY` 只提供预填搜索词，使用前仍须在 App 中确认具体地点。个人输入仅用于 Debug 配置。使用 `MiniIntegratedNavigation` scheme 的 Debug 配置和本机签名，在已授权 iPhone 上测试。个人配置和生成的个人构建仅在本机使用。真实 SDK 按隐私同意处理搜索词、所选地点与导航所需位置。

有合规的 SDK 目录后，可以用同一检查脚本验证设备版链接、资源和 Debug／Release 的配置隔离。脚本使用合成输入，并关闭签名。

```sh
python3 -I IntegratedNavigation/verify-builds.py --sdk-root IntegratedNavigation/.sdk/verified
```

## 验证范围

版本 1.1（2）的基础版已通过 iPhone 15 Pro 模拟器编译。集成版已用真实高德 SDK 完成无 Key 的 arm64 iPhoneOS 链接，并核对产物符号。Core 141 项和导航 16 项宿主测试通过。真机签名与安装、真实高德鉴权、实地地址搜索与 GPS 引导、实车 OBD 表现和前挡玻璃光学仍待验证。

视觉验收仍有已知裁切。返回普通仪表并恢复视频后，竖屏部分镜头的车体左缘和横屏近景的前轮下缘仍会被裁切，原因待确认。

现有两份现场样本均缺少完整的 `0120` / `0140` 支持链，也未见 `415E` 响应。该车是否支持 `015E` 仍待确认。

[入门与构建](START_HERE.md) · [验收边界](docs/06_ACCEPTANCE.md) · [仓库结构](docs/REPO_TREE.md)
