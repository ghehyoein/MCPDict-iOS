# 汉字音典 iOS

汉字音典的 iOS 客户端。支持 iOS 17 及更新版本。

## 安装

在 [Releases](https://github.com/ghehyoein/MCPDict-iOS/releases) 下载 `MCPDict-iPhone-unsigned.ipa`。该附件为未签名安装包，需要使用支持 IPA 的签名安装工具完成签名与安装；直接打开下载文件不能安装。

使用 AltStore Classic 时，按照 [官方安装指南](https://faq.altstore.io/altstore-classic/how-to-install-altstore-classic) 配置 AltServer 和 AltStore，在 My Apps 中导入 IPA。支持的平台、账号要求和设备设置以工具的官方文档为准。

侧载应用的有效期与账号和签名方式有关。AltStore 的刷新与限制参见 [官方使用说明](https://faq.altstore.io/altstore-classic/your-altstore)。

## 数据与源码

语言点档案和字表来自 [osfans/MCPDict](https://github.com/osfans/MCPDict)。各版本的数据快照以相应源代码和发布附件为准。上游许可说明见仓库中的 `UPSTREAM-LICENSE.txt`（如该版本提供）。

## 模拟发音引擎

`tools/bundle_tables.py` 会在打包字表时自动取 [mcpdict-ipa-tts](https://github.com/ghehyoein/mcpdict-ipa-tts) 的 `main`，一次构建固定到同一个提交。语音规则、模型、字表和词表读音处理均由该仓库维护。构建日志和 `BundledTables/IPA-REVISION.txt` 记录实际版本。需要复现时，在打包前设置 `IPA_TTS_REVISION` 为该版本的完整提交 SHA。

单独验证语音包可运行 `python3 tools/build_ipa_voice.py /tmp/ipa-voice`。App 在设备上离线合成，不下载可执行更新。原项目变更随下一次打包进入 App，已安装用户需更新应用。
