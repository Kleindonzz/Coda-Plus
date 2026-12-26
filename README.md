<p align="center">
  <img src="docs/assets/icon.png" width="128" alt="Coda 图标">
</p>

<h1 align="center">Coda-Plus</h1>

<h3 align="center">好的音乐，没有“围墙”</h3>

<p align="center">面向 Mac、iPhone 与 iPad 的原生 SwiftUI 音乐客户端。基于 [Wow-CaiCai/Coda](https://github.com/Wow-CaiCai/Coda) 的增强版。</p>

<p align="center">
  macOS 15+ · iOS / iPadOS 16+ · 开源免费
</p>

<p align="center">
  <a href="https://t.me/+pn4N_e-CBCZiMTc9">加入 Telegram 交流群</a>
</p>

<p align="center">
  <img src="docs/assets/screenshots/mac/player.png" width="88%" alt="Mac 正在播放：同步歌词与流动背景">
</p>

<p align="center">
  <img src="docs/assets/screenshots/ios/bigcover-1.png" width="19%" alt="正在播放：果实">
  <img src="docs/assets/screenshots/ios/bigcover-2.png" width="19%" alt="正在播放：WILDFLOWER">
  <img src="docs/assets/screenshots/ios/bigcover-4.png" width="19%" alt="正在播放：海浪">
  <img src="docs/assets/screenshots/ios/bigcover-6.png" width="19%" alt="正在播放：阿司匹林">
  <img src="docs/assets/screenshots/ios/bigcover-11.png" width="19%" alt="正在播放：Havana">
</p>

---

## Coda-Plus 更新功能与 Bug 修复

### 2026-12-26

**新增功能**

- **前往歌曲来源歌单**：从歌单播放的歌曲，可在正在播放页的「更多」菜单、底部播放栏菜单、播放队列右键/长按菜单中一键跳回来源歌单（对应原项目 Issue #98）。
- **定位正在播放歌曲**：歌单页右下角新增悬浮定位按钮，点击滚动到正在播放歌曲所在位置并高亮；若歌曲被搜索过滤隐藏，会先清除过滤再定位。
- **播放队列右键菜单**：桌面端队列行支持右键菜单，iPad 队列支持长按菜单，包含播放、下一首播放、下载、收藏、前往来源歌单、查看专辑/歌手、复制链接、分享、从队列移除等操作。

**Bug 修复**

- 修复底部播放栏菜单中「查看专辑 / 查看歌手」点击无反应的问题（此前缺少导航环境）。
- 修复资料库封面流转场被外部导航打断后不能滑动/进入歌单的问题。
- 修复定位按钮对插件歌曲不显示的问题（多重匹配），iOS 播放栏长按呼出菜单。
- 窗口不可见时暂停资料库周期刷新；无变化时不再级联重载页面；修复同一插件被重复询问取流的问题。

## 横过来，翻一翻封面。

iPhone 横屏时，音乐库、歌单与专辑变成带倒影的封面流，滑过每张封面都有轻微的触感反馈。

<p align="center">
  <img src="docs/assets/screenshots/ios/coverflow-library.png" width="48%" alt="封面流：音乐库">
  <img src="docs/assets/screenshots/ios/coverflow-songs.png" width="48%" alt="封面流：歌单中的歌曲">
</p>
<p align="center"><sub>Cover Flow</sub></p>

## 每张封面，都是一种颜色。

正在播放页从专辑封面取色，背景随旋律缓缓流动。冷调的深海、暖调的落日、黑白的森林，每首歌都有自己的房间。

<p align="center">
  <img src="docs/assets/screenshots/ios/bigcover-3.png" width="23%" alt="正在播放：爱人">
  <img src="docs/assets/screenshots/ios/bigcover-5.png" width="23%" alt="正在播放：太聪明">
  <img src="docs/assets/screenshots/ios/bigcover-7.png" width="23%" alt="正在播放：浴室">
  <img src="docs/assets/screenshots/ios/bigcover-8.png" width="23%" alt="正在播放：总有一天你会出现在我身边">
</p>
<p align="center">
  <img src="docs/assets/screenshots/ios/bigcover-9.png" width="23%" alt="正在播放：不称职的天才">
  <img src="docs/assets/screenshots/ios/bigcover-10.png" width="23%" alt="正在播放：暴风雨">
  <img src="docs/assets/screenshots/ios/bigcover-12.png" width="23%" alt="正在播放：Cruel Summer">
  <img src="docs/assets/screenshots/ios/bigcover-13.png" width="23%" alt="正在播放：exile">
</p>
<p align="center">
  <img src="docs/assets/screenshots/ios/player-4.png" width="23%" alt="正在播放：还在流浪">
  <img src="docs/assets/screenshots/ios/player-5.png" width="23%" alt="正在播放：我不难过">
  <img src="docs/assets/screenshots/ios/player-7.png" width="23%" alt="正在播放：スパークル">
  <img src="docs/assets/screenshots/ios/player-14.png" width="23%" alt="正在播放：我想念">
</p>
<p align="center"><sub>封面取色的正在播放页</sub></p>

## 歌词，随音乐一起流动。

逐行同步，也可逐字同步，支持人工校对的 AMLL TTML 歌词。翻译就在原文下方，日语歌曲附带罗马音与假名注音。歌词来源在多个平台间自动优选，只留下正文，不再被作词、作曲、版权声明打断。

<p align="center">
  <img src="docs/assets/screenshots/ios/lyrics-6.png" width="23%" alt="逐字歌词：我想念">
  <img src="docs/assets/screenshots/ios/lyrics-7.png" width="23%" alt="逐字歌词：绅士">
  <img src="docs/assets/screenshots/ios/lyrics-4.png" width="23%" alt="逐字歌词：季候风">
  <img src="docs/assets/screenshots/ios/comments.png" width="23%" alt="歌曲评论">
</p>
<p align="center"><sub>歌词 · 评论</sub></p>

## 专辑与歌单，各有各的样子。

页面底色同样取自封面，深色专辑沉静，浅色专辑明亮。封面、曲目数、时长与发行日期安放在同一处，一键播放或收藏。

<p align="center">
  <img src="docs/assets/screenshots/ios/album-3.png" width="23%" alt="专辑：11月的萧邦">
  <img src="docs/assets/screenshots/ios/album-5.png" width="23%" alt="专辑：魔杰座">
  <img src="docs/assets/screenshots/ios/album-7.png" width="23%" alt="专辑：ヨスガノソラ">
  <img src="docs/assets/screenshots/ios/album-12.png" width="23%" alt="专辑：君の名は。">
</p>
<p align="center">
  <img src="docs/assets/screenshots/ios/album-10.png" width="23%" alt="专辑：未完成">
  <img src="docs/assets/screenshots/ios/album-13.png" width="23%" alt="专辑：初。爱">
  <img src="docs/assets/screenshots/ios/album-16.png" width="23%" alt="专辑：署前街少年">
  <img src="docs/assets/screenshots/ios/album-17.png" width="23%" alt="专辑：绅士">
</p>
<p align="center"><sub>专辑</sub></p>

---

## 每块屏幕，都是原生体验。

一套 SwiftUI 界面，随窗口大小、设备尺寸与横竖屏自然适配。

### iPhone

握在手里刚刚好。喜欢的音乐、创建与收藏的歌单、最近播放、下载与云盘，都在你的资料库里。迷你播放条轻点即放大为正在播放页；横过来，页面一分为二：左边是封面，右边是歌词。

<p align="center">
  <img src="docs/assets/screenshots/ios/lyrics.png" width="18%" alt="正在播放：歌词">
  <img src="docs/assets/screenshots/ios/landscape-player.png" width="64%" alt="横屏正在播放与同步歌词">
</p>
<p align="center"><sub>iOS 26 正在播放</sub></p>

### iPad

侧边栏收纳平台、资料库与歌单，悬浮迷你播放条始终触手可及。横屏时，推荐货架横向舒展，探索页按分类陈列歌单，正在播放与歌词或评论并排而立。

<p align="center">
  <img src="docs/assets/screenshots/ipad/home.png" width="48%" alt="横屏推荐与侧边栏">
  <img src="docs/assets/screenshots/ipad/explore.png" width="48%" alt="探索：搜索与分类歌单">
</p>
<p align="center">
  <img src="docs/assets/screenshots/ipad/player.png" width="48%" alt="横屏正在播放与同步歌词">
  <img src="docs/assets/screenshots/ipad/comments.png" width="48%" alt="横屏正在播放与歌曲评论">
</p>
<p align="center">
  <img src="docs/assets/screenshots/ipad/playlist.png" width="48%" alt="歌单页双列歌曲">
  <img src="docs/assets/screenshots/ipad/artist.png" width="48%" alt="歌手页与热门单曲">
</p>
<p align="center">
  <img src="docs/assets/screenshots/ipad/search.png" width="48%" alt="聚合搜索">
  <img src="docs/assets/screenshots/ipad/library.png" width="48%" alt="音乐库">
</p>
<p align="center"><sub>iPadOS 26 · 推荐 · 探索 · 正在播放 · 评论 · 歌单 · 歌手 · 搜索 · 音乐库</sub></p>

### Mac

为桌面而生的大画布。侧边栏一目了然，悬浮播放条安静地停在底部，点开即放大为全屏播放页，把歌词变成整面墙的风景。

<p align="center">
  <img src="docs/assets/screenshots/mac/home.png" width="48%" alt="Mac 推荐页与侧边栏、悬浮播放条">
  <img src="docs/assets/screenshots/mac/explore.png" width="48%" alt="Mac 探索页">
</p>
<p align="center">
  <img src="docs/assets/screenshots/mac/lyrics.png" width="48%" alt="Mac 正在播放与同步歌词">
  <img src="docs/assets/screenshots/mac/comments.png" width="48%" alt="Mac 正在播放与歌曲评论">
</p>
<p align="center">
  <img src="docs/assets/screenshots/mac/album.png" width="48%" alt="Mac 专辑页">
  <img src="docs/assets/screenshots/mac/artist.png" width="48%" alt="Mac 歌手页">
</p>
<p align="center"><sub>macOS · 推荐 · 探索 · 正在播放 · 评论 · 专辑 · 歌手</sub></p>

## 还有更多内容等你探索

- **AutoMix**：在设备上分析节拍与小节，让前后两首歌自然衔接；也可改为固定交叉淡化。
- **听歌报告**：按周、月、年或全部时间统计时长、常听歌曲与歌手，可生成分享卡片。
- **离线与缓存**：下载歌曲离线播放，边播边缓存；没有插件也能播放已下载的歌曲。
- **收藏与评论**：一首歌可收藏到任一平台的歌单，评论栏可切换平台查看。
- **iCloud 同步**：账号、插件与偏好设置在多台设备间保持一致。

## 下载

前往 [Releases](https://github.com/Wow-CaiCai/Coda/releases) 获取最新版本，更新内容见 [CHANGELOG](CHANGELOG.md)。

- **Mac**：使用 ad-hoc 签名，未经公证，首次打开需在「系统设置 › 隐私与安全性」中允许。支持 Apple 芯片与 Intel，应用内置自动更新。
- **iPhone / iPad**：提供未签名 IPA，可通过 AltStore 或 SideStore 安装，并添加源以接收更新。
- 安装后请先在「设置 › 插件」添加插件，才能搜索和播放在线内容。

## 交流

欢迎加入 [Coda Telegram 交流群](https://t.me/+pn4N_e-CBCZiMTc9)，交流使用心得、反馈问题与建议。

## Contributors

<table>
  <tr>
    <td align="center">
      <a href="https://github.com/Kleindonzz">
        <img src="https://github.com/Kleindonzz.png" width="80" alt="Kleindonzz"><br>
        <sub><b>Kleindonzz</b></sub>
      </a><br>
      <sub>项目维护者</sub>
    </td>
    <td align="center">
      <img src="https://github.com/github.png" width="80" alt="Muse"><br>
      <sub><b>Muse</b></sub><br>
      <sub>Meta AI 个人助理 · 功能开发与构建流程</sub>
    </td>
  </tr>
</table>

Muse 负责：前往来源歌单、定位正在播放歌曲、播放队列右键菜单，以及 GitHub Actions 自动编译（macOS App + iOS IPA）。

## 站在开源的肩膀上

以下开源仓库让 Coda 成为可能；方式为「参考」的仓库仅作为协议、思路或视觉参考，未复制源码。版本、许可证与改动说明见[第三方参考索引](ThirdPartyNotices/README.md)。


| 仓库                                                                                                                                 | 在 Coda 中的作用                                 | 方式 |
| -------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------- | ------ |
| [Wow-CaiCai/Coda](https://github.com/Wow-CaiCai/Coda) | Coda-Plus 的直接上游项目 | 使用 |
| [missuo/kumone](https://github.com/missuo/kumone)                                                                                    | 上游项目                                         | 使用 |
| [youshen2/MeloX](https://github.com/youshen2/MeloX)                                                                                  | 播放引擎、AutoMix、逐字歌词与滚动动效            | 使用 |
| [mjhydri/BeatNet](https://github.com/mjhydri/BeatNet)                                                                                | AutoMix 节拍分析模型（CC BY 4.0，经 MeloX 转换） | 使用 |
| [dimitris-c/AudioStreaming](https://github.com/dimitris-c/AudioStreaming)                                                            | 流式播放                                         | 使用 |
| [amll-dev/amll-ttml-db](https://github.com/amll-dev/amll-ttml-db)                                                                    | TTML 逐字歌词（运行时下载）                      | 使用 |
| [WXRIW/Lyricify-Lyrics-Helper](https://github.com/WXRIW/Lyricify-Lyrics-Helper)                                                      | 歌词获取与 KRC 解码                              | 使用 |
| [sodahub-org/libresoda](https://github.com/sodahub-org/libresoda) · [guohuiyuan/music-lib](https://github.com/guohuiyuan/music-lib) | 加密音频解密                                     | 使用 |
| [Mintcolour/bodian-music-api](https://github.com/Mintcolour/bodian-music-api)                                                        | `lrcx` 逐字歌词解码                              | 使用 |
| [XIaodou0416/Beans-Music](https://github.com/XIaodou0416/Beans-Music)                                                                | 平台数据模型与错误类型                           | 使用 |
| [sodahub-org/sodam](https://github.com/sodahub-org/sodam)                                                                            | 听歌模式图标                                     | 使用 |
| [lucide-icons/lucide](https://github.com/lucide-icons/lucide)                                                                        | 一些界面图标                                     | 使用 |
| [sparkle-project/Sparkle](https://github.com/sparkle-project/Sparkle)                                                                | macOS 自动更新                                   | 使用 |
| [chthollyphile/folia-major](https://github.com/chthollyphile/folia-major)                                                            | 插件能力接口与数据形状                           | 参考 |
| [lyswhut/lx-music-mobile](https://github.com/lyswhut/lx-music-mobile)                                                                | 自定义音源脚本协议                               | 参考 |
| [jiajia2222/Moumusic](https://github.com/jiajia2222/Moumusic)                                                                        | 自定义音源导入与 JavaScriptCore 承载             | 参考 |
| [jayfunc/BetterLyrics](https://github.com/jayfunc/BetterLyrics)                                                                      | 流光背景与歌词高亮的视觉参考                     | 参考 |
| [FFmpeg/FFmpeg](https://github.com/FFmpeg/FFmpeg)                                                                                    | MP4 重排思路                                     | 参考 |

Coda 以 [AGPL-3.0-or-later](LICENSE) 发布；部分改编文件保留原许可证，并在文件头以 `SPDX-License-Identifier` 标明。

## 支持 Coda

Coda 开源免费。如果它对你有帮助，欢迎自愿捐赠，支持后续开发。

<p align="center">
  <img src="site/assets/donate-wechat.png" width="30%" alt="Coda 微信支付收款码">
  <img src="site/assets/donate-alipay.png" width="30%" alt="Coda 支付宝收款码">
</p>
<p align="center"><sub>微信扫一扫 · 支付宝扫一扫</sub></p>
