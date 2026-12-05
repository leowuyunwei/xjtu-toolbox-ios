# 岱宗盒子 iOS

此项目于 2026-11-25 改编自 [西交工具箱 Android](https://github.com/yeliqin666/xjtu-toolbox-android)，是最低支持 iOS 17 的原生 SwiftUI 客户端。按 GPL-3.0 发布；社区功能暂不实现。

## 已接入

- **统一身份认证与长效保活**：在学校官方网页完成登录，App 不读取或保存密码；内置 30 天滚动持久化 Cookie 守护、CAS `TGC` 自动无感续签及前后台保活，并在登录完成后自动刷新主页数据。
- **教务课表、成绩明细与考试安排**：直接从 `jwxt.xjtu.edu.cn` 读取当前学期课表（支持任意教学周浏览与冬/夏作息时间）、成绩单（支持学期筛选、GPA、百分制加权均分及平时/期末成绩占比明细）与期末考试安排倒计时（考场与座位号）。
- **思源学堂（LMS）**：对接 `lms.xjtu.edu.cn`，同步未交作业与在线测试截止倒计时（DDL）、课程列表、课程活动/作业详情、批改得分评语及课程公告。
- **空闲教室查询**：支持免登录的每日全天 1–11 节次快照（四校区教学楼可视化）与教务系统实时直查双数据源。
- **官方校历与作息时间表**：对接 `workflow.xjtu.edu.cn` 校历接口，展示学期进度、工作日统计、节假日安排及冬夏季课堂作息对照表。
- **图书馆座位预约**：对接 `rg.lib.xjtu.edu.cn:8086`（校园网直连，校外自动切换 `webvpn.xjtu.edu.cn`），支持兴庆、雁塔、创新港三校区楼层/区域查询、交互式平面图与舒适热力推荐、桌面二维码扫码选座、预约、换座、入馆签到、中途离开/返回与取消预约。
- **校园卡与 WebVPN 工具**：内置网页访问 `ncard.xjtu.edu.cn` 官方余额与流水；提供校内网址与 `webvpn.xjtu.edu.cn` 双向转换及应用内共享会话直达。

登录需要网络可访问学校服务。接口为学校现有服务，返回字段或认证策略变更时可能需要更新客户端。

## 本地打开

使用 Xcode 打开 `ios/XJTUToolbox.xcodeproj`，选择 `XJTUToolbox` scheme。若要安装到实体 iPhone，需要在自己的 Apple Developer Team 下配置签名和设备 provisioning profile。

## GitHub Actions 构建

推送到 `main` 后会自动构建未签名的 iOS Simulator `.app` 和 iPhone 设备版未签名 `.ipa`，Actions artifact 保留 7 天。模拟器 `.app` 不能安装到 iPhone；设备版 `.ipa` 需先由你的 7 天签名工具签名后再安装。

要生成能安装到已注册 iPhone 的 Ad Hoc `.ipa`：

1. 在 Apple Developer 账号中登记 iPhone 的 UDID，并生成包含此设备的 Ad Hoc provisioning profile。用 Apple Distribution 证书及私钥导出 `.p12`。
2. 在仓库 Settings → Secrets and variables → Actions 中添加以下 Repository secrets：
   - `IOS_CERTIFICATE_BASE64`：`.p12` 文件的 Base64 文本
   - `IOS_CERTIFICATE_PASSWORD`：导出 `.p12` 时设置的密码
   - `IOS_PROVISIONING_PROFILE_BASE64`：Ad Hoc `.mobileprovision` 文件的 Base64 文本
   - `IOS_TEAM_ID`：Apple Developer Team ID
3. 在 Actions 手动运行 `iOS Simulator Build`，勾选 `build_ipa`。构建成功后下载 `XJTUToolbox-adhoc-*` artifact，解压得到 `.ipa`。

不要把证书、私钥、密码或 provisioning profile 提交到 Git 仓库，也不要通过聊天发送私钥。Ad Hoc 包只会安装到 profile 中登记的设备。

## 许可

此客户端参考 GPL-3.0 授权的 Android 项目。本仓库按 GPL-3.0 发布并保留上游声明，详见 [`LICENSE`](LICENSE)。
