# LibreTV for Apple TV

[LibreTV](https://github.com/LibreSpark/LibreTV) 的原生 Apple TV（tvOS）客户端。tvOS 没有网页浏览器组件，没法直接打开 LibreTV 网站，所以这里用 SwiftUI 重写了一个原生 App。

- **聚合搜索**：同时搜索多个苹果CMS 采集站，同名影片合并成一张卡片
- **首页推荐**：豆瓣热门电影、剧集等分类，带豆瓣评分
- **详情页**：切换来源、选集、续播、收藏，下方显示「系列」和「同类影片」
- **播放**：系统播放器，移植了 LibreTV 的广告分片过滤，支持自动连播、在播放器里选集
- **点播源**：可以连接自己部署的 LibreTV 服务器、导入订阅链接（LibreTV / TVBox），或手动添加

App 不内置任何片源。想让 App 装好就带着片源，可以在构建前创建 `App/Sources.json`（不会被提交到 git）：
```sh
cp Config/Sources.example.json App/Sources.json   # 然后把里面的地址换成你自己的
```
格式和 LibreTV 的源列表 JSON 一样。没有这个文件也能正常构建，装好后在 App 的「设置」里添加片源即可。

## 安装到自己的 Apple TV

### 需要准备
- 一台 Mac，从 App Store 安装 **Xcode**，首次打开时勾选 **tvOS** 平台
- **XcodeGen**：`brew install xcodegen`
- 一个 Apple ID（免费的也行，但每 7 天要重装一次；付费开发者账号是一年）
- Apple TV 4K，系统 tvOS 18 或更新

### 第一次安装
1. **登录 Apple ID**：Xcode → Settings → Accounts → `+` → Apple ID
2. **填写你的 Team ID**：
   ```sh
   xcodegen generate
   open LibreTV.xcodeproj
   ```
   在 Xcode 里点左侧 LibreTV → Signing & Capabilities → Team，选你的「Personal Team」。然后到项目文件 `LibreTV.xcodeproj/project.pbxproj` 里找到 `DEVELOPMENT_TEAM = XXXXXXXXXX;`，把这个值写进 `Config/Local.xcconfig`：
   ```
   DEVELOPMENT_TEAM = XXXXXXXXXX
   ```
   这个文件不会被提交到 git。
3. **配对 Apple TV**：Apple TV 和 Mac 连同一个 Wi-Fi。
   - Apple TV 上打开：设置 → 遥控器与设备 → 遥控器 App 与设备，停在这个页面
   - Mac 上的 Xcode 里按 **⇧⌘2**（Manage Devices），在左侧找到 Apple TV，点 **Pair**，输入电视上显示的 6 位数字
   - 如果 Apple TV 提示需要开启开发者模式：设置 → 隐私与安全性 → 开发者模式
4. **安装**：
   ```sh
   ./scripts/install-to-tv.sh
   ```
   脚本会自动构建、签名，然后安装到已配对的 Apple TV 并打开 App。

### 免费 Apple ID 7 天后打不开
再运行一次 `./scripts/install-to-tv.sh` 就行，历史记录和收藏都还在。

## 添加点播源
在 App 的「设置」里有三种方式：

| 方式 | 适合 |
|---|---|
| 连接我的 LibreTV 服务器 | 自己部署过 LibreTV，导入部署时预置的源（`DEFAULT_SOURCES` / `DEFAULT_SUBSCRIPTIONS`） |
| 导入订阅链接 | 有 LibreTV 源列表 JSON 或 TVBox 配置链接 |
| 手动添加采集站 API | 单个地址，通常以 `/api.php/provide/vod` 结尾 |

在电视上打字时，iPhone 会弹出输入通知，用手机输入更方便。

**海外用户注意**：很多采集站的视频服务器只允许中国大陆 IP 访问，可能出现能搜到但播不了（403 / 404）的情况，这时可以试试 VPN。另外，Xfinity 等运营商路由器自带的安全功能可能会拦截部分采集站。

## 项目结构
```
App/            SwiftUI 界面、播放器、数据存储（tvOS）
Core/           Swift Package：采集站解析、搜索聚合、广告过滤、豆瓣、源订阅（可在 Mac 上直接测试）
Config/         签名配置（Local.xcconfig 需自己创建）、片源模板 Sources.example.json
scripts/        install-to-tv.sh 一键安装；icon/ 图标生成脚本
project.yml     XcodeGen 项目定义（.xcodeproj 由它生成，不提交）
```

运行核心逻辑测试：
```sh
cd Core && swift test
```
