# 仙小帮 iOS

###岱宗盒子计划开发ios版本，仓库负责人将参与到岱宗盒子ios端的开发之中，该项目暂停更新，欢迎各位支持岱宗盒子(*´▽｀*)。

面向西安交通大学师生的原生 SwiftUI 校园助手，支持 **iOS 17 及以上系统**。本项目改编自 [西交工具箱 Android](https://github.com/yeliqin666/xjtu-toolbox-android)，按 **GPL-3.0** 协议开源发布。

## 主要功能

### 统一身份认证与跨网访问
- **原生快捷登录与长效保活**：接入学校统一身份认证（CAS），支持短信 MFA / 安全验证、图形验证码与多身份选择；勾选长期保持后，凭据仅加密保存于本机 iOS Keychain（不上传任何第三方服务器），搭配 30 天滚动持久化 Cookie 与后台定时探活，大幅减少重复登录。
- **校外 WebVPN 自动切换**：校内直连、校外自动切换 `webvpn.xjtu.edu.cn` 访问图书馆、课程考勤、教材教参及体育场馆等服务；内置校内网址与 WebVPN 链接双向转换及共享会话网页预览。
- **电脑扫码登录**：支持扫描统一身份认证电脑端登录二维码，在手机端二次确认完成授权。

### 课表、我的日程与官方校历
- **7×11 周课表网格与调停课联动**：支持全学期周次切换、左右滑动切周、实时当前时间指示线、法定节假日「休」角标、同时段重课并排显示、冬/夏作息时间与教务调停补课/未排课明细；支持一键导出 `.ics` 文件至系统日历。
- **我的日程与首页天气**：自动汇入课程与考试安排，支持自建/编辑个人日程；首页展示今日下一个未结束日程及西安实时天气图标。
- **官方校历**：对接学校官方校历，展示学期进度、教学周数、工作日统计、节假日安排及冬夏 1–11 节作息表。

### 学业与教务
- **成绩查询与 GPA 模拟器**：支持移动教务分项成绩（平时/期中/实验/期末与占比）实时查看、关键词搜索与排序、交互式加课/剔除 GPA 模拟测算，自动排除「通过/合格/免修」课程。
- **官方电子成绩单 PDF**：原生对接 `dzpz.xjtu.edu.cn`，支持本科官方电子成绩单申请生成、签章进度展示、离线存档、PDF 预览与系统分享导出。
- **培养方案与毕业学分核查**：拉取主修培养方案多级课组树，融合官方完成报告与本地成绩/在修课表，支持触发重算与全校方案转专业学分试算对比。
- **思源学堂（LMS）**：同步作业与在线测试截止倒计时、课程活动、公告与得分评语；支持 H5 作业提交/修改、课件与批改附件下载预览、课堂录播/直播播放及讨论区浏览。
- **全校课表与空闲教室**：支持按学期、教师、院系、校区与节次多维检索全校开课与公选蹭课；空闲教室提供课表快照与教务实时直查双源模式。
- **教材教参原生全文阅读**：对接交大教材中心与教参平台（支持校外 WebVPN 与 TLS 自动回退），内置原生分页阅读器（双指缩放、滑动翻页、章节跳转、进度记忆），并支持从课表课程详情一键直达检索。
- **仲英学辅资料库**：免登录浏览与检索复习资料及历年卷，支持离线缓存、系统 QuickLook 预览与分享导出，并可从课表课程详情联动查找。
- **课程考勤与请假查询**：支持按学期查看出勤率、课程考勤明细、近 21 天刷卡流水及请假记录查询/撤回销假（校外自动/手动切换 WebVPN）。
- **学生评教与教师主页检索**：对接 `qms.xjtu.edu.cn` 查看分老师评教问卷、编辑评语及一键提交；免登录检索交大教师主页与研究方向。

### 校园生活与服务
- **图书馆座位预约**：覆盖兴庆、雁塔、创新港三校区（校外自动切换 WebVPN），支持交互式平面图选座、舒适度热力推荐、扫码选座及预约/换座/签到/暂离/返回/取消。
- **原生校园卡与动态付款码**：原生查询校园卡余额、待圈存、收支统计与消费流水；内置 Code128 动态付款码（自动提亮屏幕与定时刷新）及食堂加餐券管理，保留网页充值与挂失入口。
- **体育场馆预约与订单**：查询校园体育场馆多日分时段余位与个人订单，支持取消订单与跳转官方网页完成选场预订支付。
- **校车时刻与校园黄页**：免登录查询四校区校车班次、余座与停靠站点，以及分类检索校园黄页电话并一键拨号。
- **一网通办消息与智慧社区活动**：汇总事务待办、站内消息与预约提醒；支持校园活动检索、报名、取消及现场 6 位验证码签到。
- **体测成绩与学籍档案**：查询历年体质健康测试总分及单项明细；在「我的」页展示学籍档案、头像及辅导员/班主任一键拨号通讯录（排除身份证号等高敏字段）。
- **结构化工具箱**：分类整合全部 29 项校园工具，支持关键词即时搜索。

### 心栖一隅 · 情绪舒缓与分时段主题
- **情绪舒缓空间**：提供分时段暖心问候、慢呼吸减压引导（4-7-8 / 盒式 / 4-6）、情绪树洞与心情微记、精选实录自然白噪音（梧桐夜雨 / 窗边细雨 / 温柔海浪 / 林间晚风 / 静谧咖啡馆，支持息屏循环播放）与专注计时，以及交大解忧签。
- **分时段情绪主题与夜间深色模式**：随晨曦、朝气、明朗、静谧、暮色、夜色六个时段自动切换柔和主题配色，19:30 起自动启用深色模式，并可在「我的」页切换自动/跟随系统/浅色/深色外观。

> 登录与数据同步需网络可访问学校服务。接口基于学校现有网页服务，若学校认证策略或接口字段变更，客户端将随版本更新适配。

## 下载与安装

请前往本仓库的 [**GitHub Releases**](https://github.com/leowuyunwei/xjtu-toolbox-ios/releases/tag/v0.4.21) 页面下载最新正式版安装包（**仙小帮 iOS `v0.4.21`**，Build `34`）：

- Release 页面：<https://github.com/leowuyunwei/xjtu-toolbox-ios/releases/tag/v0.4.21>
- 安装包文件：`XianXiaoBang-v0.4.21-unsigned.ipa`
- 文件直链：<https://github.com/leowuyunwei/xjtu-toolbox-ios/releases/download/v0.4.21/XianXiaoBang-v0.4.21-unsigned.ipa>
- 文件大小：`14490193` 字节（约 13.82 MiB）
- SHA-256：`2096f181038624d8b845f7f36ff24844de5fc79fea36809812d5125fac47898b`

安装步骤：
1. 下载 `XianXiaoBang-v0.4.21-unsigned.ipa`（**未签名真机 IPA**，支持 iOS 17 及以上 iPhone 设备）。
2. 使用自签工具（如 AltStore、SideStore、Sideloadly、爱思助手等 7 天签名工具，或自有 Apple Developer 证书）对其签名后安装到 iPhone。
3. **平滑升级**：应用沿用原 Bundle ID `cn.xjtu.toolbox.ios`，旧版「帮小仙 / 岱宗盒子」用户直接覆盖安装即可保留本机登录凭据、Cookie 与自定义日程。

## 本地编译与 GitHub Actions 构建

### 本地编译
使用 Xcode 打开 `ios/XJTUToolbox.xcodeproj`，选择 `XJTUToolbox` scheme。若要直接安装到实体 iPhone，请在自己的 Apple Developer Team 下配置签名与设备 provisioning profile。

### GitHub Actions 自动构建
正式可用版本会归档至 [Releases](https://github.com/leowuyunwei/xjtu-toolbox-ios/releases)。同时，每次推送至 `main` 分支都会触发 GitHub Actions 自动构建未签名的 iOS Simulator `.app` 与 iPhone `.ipa`（构建 artifact 在 Actions 中保留 7 天）。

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
