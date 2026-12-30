<div align="center">

<br>

<img src="docs/logo.png" alt="EchoNest 回声巢" width="128">

<h1>EchoNest（回声巢）</h1>

<p><strong>本地文件、自己的音乐服务器和云盘，放在一起听。</strong></p>

<p>iOS 音乐播放器。没有账号，没有订阅，不做跟踪，也不提供在线曲库。</p>

[![版本](https://img.shields.io/badge/version-0.1.0%20build103-111827?style=flat-square)](https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build103)
[![iOS](https://img.shields.io/badge/iOS-18%2B-6b7280?style=flat-square)](https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build103)
[![Swift](https://img.shields.io/badge/Swift-native-6b7280?style=flat-square)](#构建)
[![许可证](https://img.shields.io/badge/license-MPL--2.0-6b7280?style=flat-square)](LICENSE)
[![Stars](https://img.shields.io/github/stars/lauranthao/EchoNest?style=flat-square&color=6b7280)](https://github.com/lauranthao/EchoNest/stargazers)

[**下载 build103**](https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build103) &nbsp;·&nbsp; [官网](https://lauranthao.github.io/EchoNest/) &nbsp;·&nbsp; [English](README.en.md) &nbsp;·&nbsp; [反馈](https://github.com/lauranthao/EchoNest/issues)

<br>

<table>
  <tr>
    <td align="center" width="33%"><img src="docs/screenshots/97BC4D05-B631-4A15-B253-27474AB8E532-photo-61F46637-BCDF-4072-9F66-B2D13A68CC10.jpg" alt="发现" width="255"></td>
    <td align="center" width="34%"><img src="docs/screenshots/556A82E1-9741-4FB5-AF1B-3A63B3A5927C-photo-626D674C-9E77-4672-ACBC-04F4CE8DED6E.jpg" alt="主页" width="255"></td>
    <td align="center" width="33%"><img src="docs/screenshots/F97582C8-CAFE-4572-98F8-E83E29C63239-photo-112B73AB-212F-42B7-80DC-0D64466756E9.jpg" alt="沉浸歌词" width="255"></td>
  </tr>
  <tr>
    <td align="center"><strong>发现</strong><br><sub>随便听听，重新发现曲库</sub></td>
    <td align="center"><strong>主页</strong><br><sub>继续播放，歌单一览</sub></td>
    <td align="center"><strong>沉浸歌词</strong><br><sub>逐字扫光，封面做背景</sub></td>
  </tr>
</table>

</div>

---

## 目录

- [为什么用 EchoNest](#为什么用-echonest)
- [截图](#截图)
- [功能](#功能)
- [安装](#安装)
- [构建](#构建)
- [常见问题](#常见问题)
- [隐私](#隐私)
- [参与](#参与)
- [许可](#许可)

---

## 为什么用 EchoNest

你的歌散在几个地方：手机里的文件、家里的服务器、云盘。EchoNest 把它们接进来，合并成一个曲库，搜索一次全覆盖，播放时按歌曲所属的来源取流、封面和歌词。

| | |
| :--- | :--- |
| **多个来源同时在线** | 本地、多台音乐服务器、多个云盘账号，可以一起连 |
| **逐字歌词** | 有逐字时间的按字扫光；缺歌词或封面的，后台自动匹配补齐 |
| **没有账号** | 不注册，不订阅，不跟踪。凭证只存在这台设备的钥匙串里 |
| **只播你自己的** | 本地文件、你自己的服务器和云盘。不绕过会员、DRM 或访问控制 |

| 项目 | 说明 |
| :--- | :--- |
| 最新版本 | 0.1.0 build103（[下载 IPA](https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build103)） |
| 系统要求 | iOS 18 或更高版本，iPhone / iPad |
| Bundle ID | `com.haostudio.echonest` |
| 发行人 | HAo Studio |
| 官网 | [中文](https://lauranthao.github.io/EchoNest/) · [English](https://lauranthao.github.io/EchoNest/en/) |
| 许可证 | [Mozilla Public License 2.0（MPL-2.0）](LICENSE) |

---

## 截图

### 界面

主页、发现、资料库、搜索，歌手页和专辑页，设置与服务器、云盘连接。

| **主页** | **发现** | **资料库** | **搜索** |
| :---: | :---: | :---: | :---: |
| <img src="docs/screenshots/556A82E1-9741-4FB5-AF1B-3A63B3A5927C-photo-626D674C-9E77-4672-ACBC-04F4CE8DED6E.jpg" alt="主页" width="200"> | <img src="docs/screenshots/97BC4D05-B631-4A15-B253-27474AB8E532-photo-61F46637-BCDF-4072-9F66-B2D13A68CC10.jpg" alt="发现" width="200"> | <img src="docs/screenshots/40F44258-8153-473E-873A-0453DB523BBE-photo-26F2E6B4-FC53-4DAA-96B3-B44ED3BB8CF6.jpg" alt="资料库" width="200"> | <img src="docs/screenshots/FD037586-87DD-4538-9B6B-1A13C13B9646-photo-4BF94776-7E7B-4AB3-9E5B-8AC376852032.jpg" alt="搜索" width="200"> |
| <sub>继续播放与歌单</sub> | <sub>随便听听</sub> | <sub>本地与全部来源</sub> | <sub>一次搜全部来源</sub> |

| **歌手页** | **专辑页** | **设置** | **服务器与云盘** |
| :---: | :---: | :---: | :---: |
| <img src="docs/screenshots/FDE50574-7A2E-45AF-AF32-95A439C2311E-photo-A5C656EB-3943-42D6-824E-A94D47F8CA59.jpg" alt="歌手页" width="200"> | <img src="docs/screenshots/0C6121F8-F6B2-48AE-B861-120F525A41C8-photo-C3A732B9-59C9-475A-B05C-3140B00F9406.jpg" alt="专辑页" width="200"> | <img src="docs/screenshots/6F43F1F2-BA75-471D-B66C-689378D6B331-photo-2AB61EC0-D79C-42D8-94B9-96C6358E464F.jpg" alt="设置" width="200"> | <img src="docs/screenshots/9DF959C4-39C8-4D55-9BC0-7660477EC6E6-photo-B2BACD83-1587-4469-B24D-E7FC5B4FD227.jpg" alt="服务器与云盘" width="200"> |
| <sub>热门单曲与专辑</sub> | <sub>曲目与页内搜索</sub> | <sub>缓存、主题、关于</sub> | <sub>多台服务器与云盘账号</sub> |

### 播放器

四种样子：极简、经典、黑胶、沉浸歌词。

| **极简** | **经典** | **黑胶** | **沉浸歌词** |
| :---: | :---: | :---: | :---: |
| <img src="docs/screenshots/3DFC4A1E-971D-4E44-9537-69FD6DB7C60F-photo-F71FE32D-AEAE-483A-B529-1586856E7CCD.jpg" alt="极简播放器" width="200"> | <img src="docs/screenshots/48FDE6FD-3D08-4A8A-89F2-F71D4E292697-photo-60E2D77B-3D0A-4CDD-BEFE-6C733474EB46.jpg" alt="经典播放器" width="200"> | <img src="docs/screenshots/F8EBB025-7A08-4815-A47B-338F30BED13B-photo-E90A2C5C-B766-4019-B621-FD7032875A1D.jpg" alt="黑胶播放器" width="200"> | <img src="docs/screenshots/F97582C8-CAFE-4572-98F8-E83E29C63239-photo-112B73AB-212F-42B7-80DC-0D64466756E9.jpg" alt="沉浸歌词" width="200"> |
| <sub>封面与歌词</sub> | <sub>熟悉的播放页</sub> | <sub>唱片转动</sub> | <sub>逐字扫光</sub> |

---

## 功能

### 来源

| 来源 | 说明 |
| :--- | :--- |
| **本地音乐** | 导入单个文件或整个文件夹。mp3、flac、ogg、opus、ape、wma、dsf、dff、wv、tta、mpc、aac、ac3、dts、amr 等格式，系统解不了的自动转码。同名歌词文件（`.lrc`、`.yrc`、`.qrc`、`.ttml` 等）自动关联；歌名、歌手、封面可以改；文件名是「歌手-歌名」时会解析出歌手 |
| **音乐服务器** | Navidrome / Subsonic / OpenSubsonic、Jellyfin、Emby、飞牛音乐（fnOS，非官方接口）、Songloft、Audiobookshelf、Plex（填自己账号的 token）。多台同时在线，每台单独保存账号；星标和服务器同步。删掉一台，它的索引、收藏、最近播放、队列、缓存和凭证一起删 |
| **SMB / NFS** | 共享只读浏览和播放。支持 SMB2、NFSv3；不支持 SMB1、SMB3 加密、强制签名、Kerberos、DFS、NFSv4。播放前整首下载到缓存 |
| **Apple Music** | MusicKit 授权后搜订阅曲库，播放资料库和订阅歌曲，需要订阅。播放走系统播放器，均衡器和倍速不生效。自签包可能缺 MusicKit entitlement，授权会失败 |
| **WebDAV 云盘** | 坚果云、Nextcloud / ownCloud、群晖 NAS、AList 桥接、通用 WebDAV。多个账号同时在线，连接后选择要扫描的目录，只索引选中的 |
| **国内云盘直连** | 阿里云盘、百度网盘、夸克、115、光鸭云盘、123 网盘。App 内登录后自动获取凭证，也可以手动填 token / Cookie，目录可选。见下方说明 |

> [!NOTE]
> 国内云盘没有面向第三方的公开音乐接口，直连走非官方接口，可能随对方改版失效，也可能触发账号风控。凭证只存在本机钥匙串，不上传，不写日志。介意的话用 WebDAV 或 AList 桥接。

### 播放

| 功能 | 说明 |
| :--- | :--- |
| 页面 | 主页、发现、资料库、搜索；歌手页、专辑页、歌单页，页内可以搜索 |
| 播放页 | 封面、歌词、队列三个面。点封面进歌词，歌词可以关、可以全屏。横滑切歌，下滑关闭。点歌手或专辑跳转 |
| 队列 | 下一首播放、加入队列、拖拽排序。随机、单曲循环、列表循环、倍速。队列和进度重启后恢复 |
| 音效 | 均衡器和音效预设，睡眠定时淡出停播，交叉淡入淡出，无缝播放（下一首提前加载） |
| 系统 | 迷你播放器；锁屏和控制中心显示封面、进度，可远程控制；后台播放；拔耳机暂停；处理音频中断；AirPlay |
| 界面 | 中文 / 英文，iPad 侧边栏。格式、采样率、码率按实际值显示 |

### 歌词和歌曲信息

| 功能 | 说明 |
| :--- | :--- |
| 逐字扫光 | 播放页背景是流动的封面，歌词在上面。有逐字时间的（YRC、QRC、TTML、增强 LRC、服务器逐字歌词、文件内嵌逐字歌词）按字扫；只有行时间的按行内字数均分。可以关 |
| 自动匹配 | 缺歌词或封面的歌在后台补齐：导入的、云盘刚扫完的、播放时发现缺的。用 iTunes 台区和美区、Deezer、MusicBrainz、LRCLIB 的公开接口；判定是同一首歌才套用，版本词对不上不套；没有时长也能匹配；同专辑封面复用；旧歌启动后补齐 |
| 手动匹配 | 播放页菜单「匹配歌曲」：改歌名、歌手，自己从候选里选 |

### 曲库管理

| 功能 | 说明 |
| :--- | :--- |
| 收藏与下载 | 收藏和服务器星标同步；最近播放、随便听听；下载到本地离线听，下载队列可以取消 |
| 缓存 | 封面分内存和磁盘两级；播过的歌缓存到磁盘，下次直接播。占用、开关、清除在设置里 |
| 听歌统计 | 本机记录：开始播放记 1 次，时长只算实际播放秒数。本周 / 本月 / 今年 / 全部，Top 歌曲、歌手、专辑 |
| 歌单与备份 | 歌单导入 / 导出 `.m3u`；曲库、歌单、设置备份和恢复；批量改标签；本地和云盘文件夹浏览 |
| 局域网传歌 | App 内起服务，浏览器打开带访问码的地址上传。明文 HTTP，只在可信网络里开 |
| 主题与关于 | 浅色 / 深色多套主题。关于页有版本、官网、开源地址、隐私说明、开源许可、更新日志；可以检测更新 |

> [!NOTE]
> 小组件当前版本不包含。源码在 `ios/Widget/`，自签构建没有启用 App Group 和小组件扩展，App 里也写明了。

---

## 安装

EchoNest 不在 App Store 上架。发布的是未签名 IPA，需要自己签名安装。

1. 从 [v0.1.0-build103](https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build103) 下载 `EchoNest-0.1.0-build103.ipa`。
2. 用自己的 Apple ID 或开发者证书，通过 AltStore、SideStore、Feather、KSign 等自签工具签名，装到 iOS 18 或更高版本的设备上。
3. 免费 Apple ID 签的包 7 天过期，同时能装的数量也有限。过期重新签一次，数据还在。付费开发者账号时间更长。具体看 Apple 和自签工具的规则。

---

## 构建

需要 macOS、Xcode 和 [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）。

```bash
# 打未签名 IPA，版本和构建号读 ios/project.yml
bash scripts/build-ipa.sh

# 只生成 Xcode 工程
cd ios && xcodegen generate && open EchoNest.xcodeproj

# 测试
swift test --package-path ios
cd server && npm test
```

### 目录

| 路径 | 说明 |
| :--- | :--- |
| `ios/` | Swift Package（`PlaybackCore` 播放和各来源适配，`EchoNestUI` 界面）和 App 目标；`project.yml` 是 XcodeGen 配置 |
| `server/` | 无依赖 Node.js API：健康检查、远程配置、播放事件确认。不保存凭证、媒体地址和遥测内容 |
| `docs/` | 官网，中文和英文，GitHub Pages 发布；`docs/screenshots/` 是 App 截图 |
| `dev-docs/` | 架构、接口、隐私和部署说明 |
| `scripts/build-ipa.sh` | 打包脚本。检查版本、图标、启动屏、后台音频等，检查不过就不出 IPA |

---

## 常见问题

<details>
<summary><strong>为什么不在 App Store 上架？</strong></summary>

发布的是未签名 IPA，用自己的 Apple ID 或开发者证书自签安装，见[安装](#安装)。

</details>

<details>
<summary><strong>签名过期了，数据会丢吗？</strong></summary>

不会。重新签名安装即可，曲库、歌单和设置还在。也可以先在 App 里备份。

</details>

<details>
<summary><strong>Apple Music 授权失败？</strong></summary>

自签包可能缺 MusicKit entitlement，这种情况下授权会失败。Apple Music 需要订阅，播放走系统播放器，均衡器和倍速不生效。

</details>

<details>
<summary><strong>国内云盘直连安全吗？</strong></summary>

凭证只存在本机钥匙串，不上传，不写日志。但直连走非官方接口，可能失效，也可能触发账号风控。介意的话用 WebDAV 或 AList 桥接。

</details>

<details>
<summary><strong>账号和密码存在哪里？</strong></summary>

只存在这台设备的钥匙串里。没有 EchoNest 账号，不做跟踪，没有第三方统计。

</details>

<details>
<summary><strong>有小组件吗？</strong></summary>

当前版本不包含。源码在 `ios/Widget/`，自签构建没有启用 App Group 和小组件扩展。

</details>

<details>
<summary><strong>怎么更新？</strong></summary>

设置里可以检测更新。新版本在 [GitHub Releases](https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build103) 下载，重新签名安装。

</details>

---

## 隐私

- 没有 EchoNest 账号，没有订阅，不做行为跟踪，没有第三方统计 SDK。
- 服务器和云盘的账号、密码、token、Cookie 只存在这台设备的钥匙串里，不上传。
- 播放、封面、歌词请求在你的设备和你自己的服务器 / 云盘之间直接进行。
- 检测更新只查询最新版本号，不发送个人信息。

---

## 参与

问题和建议开 [Issue](https://github.com/lauranthao/EchoNest/issues)。改代码前先看 `dev-docs/` 里的架构和接口说明。

---

## 许可

EchoNest 使用 [Mozilla Public License 2.0（MPL-2.0）](LICENSE)。

简单说：可以商用；改过本项目的文件再分发时，那些文件要继续以 MPL-2.0 开源；自己新写的文件可以闭源，整个产品不用全部开源。

协议和商标归属见 [NOTICE](NOTICE)，第三方组件许可在 App 的「关于 → 开源许可」里。服务端是无依赖 Node.js。

---

<div align="center">

<img src="docs/logo.png" alt="EchoNest" width="44">

**EchoNest 回声巢** · HAo Studio

[下载 build103](https://github.com/lauranthao/EchoNest/releases/tag/v0.1.0-build103) &nbsp;·&nbsp; [官网](https://lauranthao.github.io/EchoNest/) &nbsp;·&nbsp; [English](README.en.md) &nbsp;·&nbsp; [回到顶部](#echonest回声巢)

</div>
