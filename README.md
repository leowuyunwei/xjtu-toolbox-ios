# 岱宗盒子 iOS

面向西安交通大学师生的原生 SwiftUI 校园助手，支持 **iOS 17 及以上系统**。本项目改编自 [西交工具箱 Android](https://github.com/yeliqin666/xjtu-toolbox-android)，按 **GPL-3.0** 协议开源发布（社区模块暂未接入）。

## 主要功能

- **统一身份认证**：通过学校官方网页完成登录，应用不读取或保存密码；自动维持登录会话，并在登录完成后同步更新主页数据。
- **课表与我的日程**：直接获取当前学期课表（支持全学期任意教学周浏览与冬/夏作息时间）；自动将课程与考试安排汇入日程，支持自建、编辑个人日程及按日/近期总览，首页展示今日下一个未结束日程。
- **成绩与考试安排**：按学期查看加权平均绩点（GPA）、百分制均分及平时/期末成绩占比明细；同步期末考试倒计时、考场与座位号。
- **思源学堂（LMS）**：同步作业与在线测试截止倒计时、课程列表、课程活动详情、批改得分评语及课程公告。
- **图书馆座位预约**：覆盖兴庆、雁塔、创新港三校区（校内直连、校外自动经 WebVPN 接入），支持交互式平面图选座、舒适度推荐、扫码选座，以及预约、换座、签到、暂离、返回与取消。
- **空闲教室与官方校历**：支持四校区教学楼全天 1–11 节空闲教室查询（提供全天课表与实时查询双模式）；对接官方校历展示学期进度、工作日统计、节假日安排及冬夏季课堂作息表。
- **校园卡与 WebVPN 工具**：内置校园卡页面查询余额与流水；提供校内网址与 WebVPN 链接双向转换及应用内直达。
- **心栖一隅 · 情绪舒缓**：包含分时段暖心问候、呼吸引导减压（4-7-8 / 盒式 / 4-6）、情绪树洞与心情微记、环境声景与小憩专注计时，以及交大解忧签。
- **分时段情绪主题与夜间深色模式**：随晨曦、朝气、明朗、静谧、暮色、夜色六个时段自动切换柔和主题配色，19:30 起自动启用深色模式，并可在「我的」页面自由切换外观模式。

> 登录与数据同步需网络可访问学校服务。接口基于学校现有网页服务，若学校认证策略或接口字段变更，客户端将随版本更新适配。

## 下载与安装

请前往本仓库的 [**GitHub Releases**](https://github.com/leowuyunwei/xjtu-toolbox-ios/releases) 页面下载最新版本的安装包（当前最新版本为 `v0.3.5` 中的 `XJTUToolbox-v0.3.5-unsigned.ipa`）：

1. 在 Releases 页面下载对应的 `*-unsigned.ipa` 文件。
2. 该安装包为**未签名真机 IPA**，支持 iOS 17 及以上 iPhone 设备。
3. 使用自签工具（如 AltStore、SideStore、Sideloadly、爱思助手等 7 天签名工具，或自有 Apple Developer 证书）对其签名后安装到 iPhone 即可使用。

## 本地编译与 GitHub Actions 构建

### 本地编译
使用 Xcode 打开 `ios/XJTUToolbox.xcodeproj`，选择 `XJTUToolbox` scheme。若要直接安装到实体 iPhone，请在自己的 Apple Developer Team 下配置签名与设备 provisioning profile。

### GitHub Actions 自动构建
正式可用版本会定期打包归档至 [Releases](https://github.com/leowuyunwei/xjtu-toolbox-ios/releases)。同时，每次推送至 `main` 分支都会触发 GitHub Actions 自动构建未签名的 iOS Simulator `.app` 与 iPhone `.ipa`（构建 artifact 在 Actions 中保留 7 天）。

如需生成直接绑定个人设备的 Ad Hoc `.ipa`：

1. 在 Apple Developer 账号中登记 iPhone 的 UDID，并生成包含此设备的 Ad Hoc provisioning profile，使用 Apple Distribution 证书及私钥导出 `.p12`。
2. 在仓库 `Settings → Secrets and variables → Actions` 中添加以下 Repository secrets：
   - `IOS_CERTIFICATE_BASE64`：`.p12` 文件的 Base64 文本
   - `IOS_CERTIFICATE_PASSWORD`：导出 `.p12` 时设置的密码
   - `IOS_PROVISIONING_PROFILE_BASE64`：Ad Hoc `.mobileprovision` 文件的 Base64 文本
   - `IOS_TEAM_ID`：Apple Developer Team ID
3. 在 Actions 中手动运行 `iOS Simulator Build`，勾选 `build_ipa`。构建成功后下载 `XJTUToolbox-adhoc-*` artifact 解压即可。

> 请勿将任何证书、私钥、密码或 provisioning profile 提交到 Git 仓库。

## 许可

本项目参考以 GPL-3.0 协议开源的 [xjtu-toolbox-android](https://github.com/yeliqin666/xjtu-toolbox-android)，遵循 GPL-3.0 发布并保留上游版权声明，详见 [`LICENSE`](LICENSE)。
