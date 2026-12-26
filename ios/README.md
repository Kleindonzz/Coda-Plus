# Coda iOS / iPadOS

支持 iOS/iPadOS 16+；使用 Xcode 打开 `CodaIOS.xcworkspace`，选择 `CodaIOS` Scheme。

iPhone 和 iPad 共用 `Sources/iOS&iPadOS/CodaIOSApp.swift` 作为 App 入口，同目录的 `Config/` 存放两端的构建设置、权限和 `Info.plist`。应用直接依赖根 Swift 包提供的 `CodaCore`，主要功能位于 `Sources/Coda`，移动端资源位于 `ios/CodaIOS/Assets.xcassets`。跨平台产品身份由根目录的 `Config/AppIdentity.xcconfig` 定义。`project.yml` 定义 XcodeGen 工程，生成的工程也纳入版本管理。修改工程定义后运行 `make project`。

CarPlay 单元测试源码位于根目录的 `Tests/CodaIOSCoreTests`，使用 `CodaIOSCoreTests` Scheme。界面测试源码位于 `CodaIOSUITests`，使用 `CodaIOS` Scheme。两个模拟器测试入口分别是 `make ios-test` 和 `make ios-uitest`，可以通过 `IOS_DESTINATION` 指定目标。

正式版标识为 `wow.caicai.coda`。开发安装通过构建参数覆盖应用标识，显示 Coda Dev，不修改项目默认团队配置：模拟器用 `wow.caicai.coda.dev`，真机用 `wow.caicai.coda.dev2`（免费开发团队无法再注册 `.dev`）。下面是真机构建命令。

```sh
xcodebuild -workspace ios/CodaIOS.xcworkspace -scheme CodaIOS -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath /tmp/coda-device-build \
  -allowProvisioningUpdates DEVELOPMENT_TEAM="$CODA_DEVELOPMENT_TEAM" \
  CODA_BUNDLE_IDENTIFIER=wow.caicai.coda.dev2 \
  INFOPLIST_KEY_CFBundleDisplayName='Coda Dev' build
```

命令在仓库根目录执行。签名团队需匹配有效证书和设备描述文件；安装说明与设备约定见 [AGENTS.md](../AGENTS.md)。iPad 必须显式选择 Network 连接，无线不可用时停止该设备部署并报告。安装后不启动 App、测试 Runner 或辅助功能检查；不卸载 Kumone。

CarPlay 默认关闭，仅拥有 Apple 授权后执行 `make configure-carplay`。不要为重命名开启新的权限。

仅在构建与签名验证成功后执行 iPad 无线安装：

```sh
python3 Scripts/deploy-ipad-network.py /tmp/coda-device-build/Build/Products/Debug-iphoneos/CodaIOS.app
```

该脚本依赖本机 pymobiledevice3，显式选择 Network，验证安装版本并关闭会话，不启用辅助功能检查。

## 播放器小组件（CodaWidget）

`CodaWidget` 是 WidgetKit 扩展（小/中/大号），嵌入主 App 的 `PlugIns/`，标识为 `$(CODA_BUNDLE_IDENTIFIER).widget`。它不链接 `CodaCore`：主 App 通过 App Group `group.$(CODA_BUNDLE_IDENTIFIER)` 的共享 defaults 发布正在播放快照（封面、歌名、歌手、进度、封面平均色），并把降采样封面缓存进共享容器；小组件据此渲染融色背景。共享源码在 `CodaWidgetShared/`，同时编译进两个 target；`CodaWidgetAppGlue.swift` 仅主 App 编译，负责写快照与执行命令。主 App 侧的播放状态来自 `CodaCore` 的 `WidgetPlaybackBridge`。

播放/暂停与切歌按钮需要 iOS 17+（交互式小组件 + `AudioPlaybackIntent`，由主 App 在后台执行）；iOS 16 上小组件仅展示，点击打开 App 的播放页（`coda://now-playing`）。

签名注意：

- 两个 App ID 都需要 App Groups 能力并包含上述 group，否则真机签名失败。自动签名会在首次构建时注册；免费团队亦可使用 App Groups，但 group 标识须能在该团队下注册。
- 开发版覆盖标识时改用 `CODA_BUNDLE_IDENTIFIER=wow.caicai.coda.dev2`（见上方命令），不要再覆盖 `PRODUCT_BUNDLE_IDENTIFIER`：命令行覆盖对所有 target 生效，会让主 App 与小组件同标识而无法嵌入。覆盖 `CODA_BUNDLE_IDENTIFIER` 后小组件自动变为 `…dev2.widget`、group 变为 `group.…dev2`。
- 未签名 IPA（CI 的 `CODE_SIGNING_ALLOWED=NO`）会包含未签名的 `CodaWidget.appex`。重签名工具必须同时签扩展并保留 App Group entitlement，小组件才能读到播放状态；若工具剥离 entitlement 或改标识后 group 对不上，小组件会降级为“未在播放”空状态（仍可点击打开 App），不会导致 App 无法安装或崩溃。TrollStore 安装可完整保留 entitlement。
