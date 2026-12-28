<p align="center"><img src="docs/logo.png" alt="EchoNest" width="120"></p>

**简体中文** · [English](README.en.md)

# EchoNest（回声巢）

**EchoNest（回声巢）——本地 + 服务器 + 云盘音乐播放器。**

EchoNest 是一个 iOS 本地与自有服务器音乐播放器：把你自己的本地歌曲、你自己架的音乐服务器、你自己的云盘，合并成一个曲库来听。没有账号、没有订阅、不做跟踪，也不提供任何在线曲库——能听什么，取决于你自己的文件、服务器和云盘里有什么。

- 最新发布：**0.1.0 build27**（[下载 IPA](https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build27)）
- 系统要求：iOS 16 或更高版本（iPhone / iPad，大屏与折叠形态自适应布局）
- Bundle ID：`com.haostudio.echonest`
- 发行人：HAo Studio
- 官网：https://lauranthao.github.io/EchoNest/（[中文](https://lauranthao.github.io/EchoNest/) · [English](https://lauranthao.github.io/EchoNest/en/)）

## 功能

### 曲库来源（可同时连多个）

- **本地音乐**：导入单个文件或整个文件夹（mp3 / m4a / aac / flac / wav / aiff / alac / m4b / caf 等），同名 `.lrc` 歌词自动关联；可编辑歌名 / 歌手 / 专辑、导入歌词、自定义封面。文件名是「歌手-歌名」时自动解析歌手。
- **音乐服务器（多台同时在线）**：Navidrome / Subsonic / OpenSubsonic、Jellyfin 原生协议、Plex（填你自己账号的 token）。另支持 SMB / NFS 共享只读浏览播放（SMB2、NFSv3；不支持 SMB1、SMB3 加密、强制签名、Kerberos、DFS、NFSv4，播放为整首下载缓存后播）。每台服务器单独保存账号，曲库、搜索并发合并，歌曲按所属服务器播放、取封面、取歌词、同步星标；删掉一台服务器，它的数据（索引、收藏、最近、队列、缓存、凭证）一并删除。
- **WebDAV 云盘（多个账号同时在线）**：坚果云、Nextcloud / ownCloud、群晖 NAS、AList 桥接、通用 WebDAV 预设；连接后可多选要扫描的目录，只索引选中的目录。
- **国内云盘直连**：阿里云盘、百度网盘、夸克、115、天翼云盘，用你自己的 token / Cookie 连接，目录可选。注意：这几家没有面向第三方的公开音乐接口，直连走的是非官方接口，可能随对方改版失效，也可能触发账号风控；凭证只存在本机钥匙串，不上传、不进日志。介意的话请改用 WebDAV 或 AList 桥接。

### 播放与界面

- 主页 / 发现 / 资料库 / 搜索四页，歌手页、专辑页、歌单页，统一搜索（本地 + 全部服务器 + 全部云盘）。
- 全屏播放页：封面 / 歌词 / 队列三面、点封面进歌词、歌词可关闭与全屏、播放页直达睡眠定时与 EQ、点歌手或专辑跳转、横滑切歌、下滑关闭、系统音量滑杆、AirPlay。歌手 / 专辑 / 歌单页含页内搜索、三钮操作行与热门单曲货架。
- 迷你播放器、锁屏与控制中心 Now Playing（封面、进度、远程控制）、后台播放、耳机拔出暂停、音频中断处理。
- 队列：下一首播放、加入队列、拖拽排序、随机 / 单曲循环 / 列表循环、倍速，队列与进度重启恢复。
- 歌词：服务器结构化歌词、经典 LRC、同目录同名 `.lrc`，同步高亮、点行跳转；没有时间轴的纯文本歌词静态显示，不伪造时间。
- 收藏与服务器星标同步、最近播放、随便听听、下载到本地离线听。
- 缓存：封面两级缓存（内存 + 磁盘），歌曲音频缓存（播过的歌缓存到磁盘，下次直接播，不重新拉流）；占用大小、开关、清除都在设置里。
- 设置里有关于页（版本、官网、开源地址、发行人、隐私说明、开源许可、反馈、鸣谢、更新日志）和检测更新。
- 均衡器 EQ 与音效预设（真音频处理）、睡眠定时（淡出停播）、交叉淡入淡出与无缝播放（下一首预加载）。
- 桌面小组件与锁屏小组件（自签可能剥离 App Group / 扩展，小组件数据可能不更新甚至装不上，界面已写明）。
- 播放统计与听歌报告（本机真实记录：开播记 1 次、时长只算实际播放秒数，本周 / 本月 / 今年 / 全部，Top 歌曲 / 歌手 / 专辑）、歌单导入 / 导出 .m3u、本地与云盘文件夹浏览、格式 / 采样率 / 码率真实显示（不虚标）。
- 备份与恢复（曲库、歌单、设置导出导入）、多套主题换肤（浅 / 深）、离线下载管理（队列真取消、已下载管理、占用空间）、批量编辑标签。
- 局域网 Wi-Fi 传歌：App 内起服务，浏览器打开带访问码的地址上传进曲库（明文 HTTP，只在可信网络开启）。
- 在线歌词 / 封面 / 歌曲信息搜索匹配：MusicBrainz、iTunes Search、LRCLIB 公开接口，严格匹配歌手 + 歌名 + 时长，匹配不上不套，可手动选候选。
- 中文 / 英文界面切换，iPad 侧边栏完整适配。

## 截图

<p><img src="docs/screenshots/home.png" alt="主页" width="180"> <img src="docs/screenshots/discover.png" alt="发现" width="180"> <img src="docs/screenshots/library.png" alt="资料库" width="180"> <img src="docs/screenshots/search.png" alt="搜索" width="180"> <img src="docs/screenshots/player.png" alt="播放器" width="180"> <img src="docs/screenshots/settings.png" alt="设置" width="180"> <img src="docs/screenshots/about.png" alt="关于" width="180"> <img src="docs/screenshots/eq.png" alt="均衡器" width="180"> <img src="docs/screenshots/stats.png" alt="听歌报告" width="180"></p>

## 安装（自签）

EchoNest 不上架 App Store，发布的是未签名 IPA，需要自签安装：

1. 下载最新 Release 里的 `EchoNest-0.1.0-build27.ipa`：https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build27
2. 用你自己的 Apple ID / 开发者证书，通过任意自签工具（如 AltStore、SideStore、Feather、KSign 等）签名后安装。
3. 免费 Apple ID 自签有 7 天有效期和同时安装数量限制，到期需重新签名；付费开发者账号有效期更长。具体以 Apple 与自签工具的规则为准。

## 构建

需要 macOS、Xcode 和 [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）。

```bash
# 打未签名 IPA（版本/构建号从 ios/project.yml 读取，产物 ios/EchoNest-<版本>-build<构建号>.ipa）
bash scripts/build-ipa.sh

# 只生成 Xcode 工程
cd ios && xcodegen generate && open EchoNest.xcodeproj

# 跑测试
swift test --package-path ios
cd server && npm test
```

仓库结构：

- `ios/`：Swift Package（`PlaybackCore` 播放与各来源适配 + `EchoNestUI` 界面）和 App 目标，`project.yml` 为 XcodeGen 配置。
- `server/`：无依赖 Node.js API（健康检查、远程配置、播放事件确认），不保存凭证、媒体地址或遥测内容。
- `docs/`：官网（中文 + 英文），GitHub Pages 发布。
- `dev-docs/`：架构、接口、隐私与部署说明。
- `scripts/build-ipa.sh`：打包脚本，含包内版本、图标、启动屏、后台音频等自检，检查不过不产出 IPA。

## 隐私

- 没有 EchoNest 账号，没有订阅，不做行为跟踪，不内置第三方统计 SDK。
- 服务器与云盘的账号、密码、token、Cookie 只存在这台设备的钥匙串（Keychain）里，不上传到任何 EchoNest 服务器。
- 播放、封面、歌词请求直接在你的设备与你自己的服务器 / 云盘之间进行。
- 检测更新时只向公开更新源查询最新版本号，不发送个人信息。
- EchoNest 只播放你有权访问的内容：本地文件、你自己服务器和你自己云盘里的音乐。它不绕过任何会员、DRM 或访问控制。

## 许可

EchoNest 以 [Mozilla Public License 2.0（MPL-2.0）](LICENSE) 开源。

选 MPL-2.0 的原因：商用可用；文件级 copyleft——改过本项目的文件再分发时，那些文件须继续以 MPL-2.0 开源；你自己新写的文件可以闭源，整个产品不必全部开源。比 GPL 更适合「开源 + 商业版并行」，比 MIT 更能保证回馈的修改不被直接闭源拿走。

协议与商标归属见 [NOTICE](NOTICE)。EchoNest 未使用第三方开源库：iOS 端只用 Apple 系统框架，服务端为无依赖 Node.js。
