# MovieDock

适用于 Apple 芯片 Mac 的原生影片整理工具。选择一个目录，核对影片资料和封面，再按片商整理到本机。可选的飞牛 NAS 归档支持查重、顺序复制和写后校验。

[下载 MovieDock 1.0](https://github.com/yongtongXU/MovieDock/releases/tag/v1.0) · [MIT 许可证](LICENSE) · [NAS 配置模板](config.example.json)

![MovieDock 在测试片库中按片商和演员筛选，右侧预览封面和影片信息](docs/library.png)

界面示例使用合成测试视频和演示资料。

## 安装

需要 Apple 芯片、macOS 14 或更新版本。下载 `MovieDock-1.0-macOS-arm64.zip`，解压后将 `MovieDock.app` 拖入「应用程序」。发行包使用本机临时签名，未经 Apple 公证。若系统阻止打开，可按下方步骤从源码构建。

常见视频可直接使用 AVFoundation 扫描、播放和截帧。为了支持更多封装格式、读取更完整的编码信息，以及预览部分 WMV 和 MKV 文件，建议在本机安装包含 ffmpeg 与 ffprobe 的 [FFmpeg](https://ffmpeg.org/)。

```sh
brew install ffmpeg
```

程序自动查找 `/opt/homebrew/bin` 和 `/usr/local/bin`。兼容预览会生成最长 24 秒的临时片段，换段可能短暂停顿。不会替换原视频。

## 整理第一部影片

在访达新建下面的目录，选中最外层的 movie 即可。第一次使用建议先用少量文件的副本试跑。

```text
movie/
├── ToDo/
│   ├── ABC-001 片名 #演员甲、演员乙.mp4
│   └── ABC-001.jpg
└── Complete/
```

1. **检查列表**。扫描只读。上面的文件名仅演示格式。若番号无法识别，请手动指定片商。ToDo 和 Complete 可以分别排序、多选片商和演员。每类匹配任一项，不同类别之间取交集。
2. **核对资料**。点击影片可以编辑未整理的资料、查看 NFO 和目标路径。需要联网查询时，点「刮削匹配」选择站点和候选项。还可使用本机原图，或在视频预览中按 ⌘⇧E 截帧。更换已整理影片的配图时会先备份旧图及 NFO。
3. **确认操作**。默认勾选全部，点击行只切换预览。批量操作仅处理当前筛选结果中已勾选且符合条件的影片。重新扫描或退出前请注意尚未写入的修改。
4. **只整理本机** 会将 ToDo 中的视频和匹配的原图移入 Complete，按片商和单片目录归类，并生成 NFO、poster、fanart、thumb。配图保留完整画面。整理会改动本机文件，请先核对确认框中的路径。

## 可选的飞牛 NAS 归档

本机操作无需 NAS。界面中的 HGST 代表用户配置的归档目标。该功能需要已授权的 fnos-cli、本机 OpenSSH、飞牛端的 Python 3 和已正确挂载的归档盘。

在「MovieDock → 显示 NAS 配置文件…」中创建或定位 `~/Library/Application Support/MovieDock/config.json`。按 [模板](config.example.json) 编辑后重启应用。请只使用自己信任的配置与命令行工具。

| 字段 | 含义 |
| --- | --- |
| ssh | SSH 登录目标，形如 user@nas.example。须先核对主机指纹并在本机建立 known_hosts 记录 |
| archive | NAS 物理归档根目录的绝对路径，须预先创建 |
| mount | 归档盘在 NAS 上的实际挂载点 |
| fnos_alias | 飞牛文件管理器映射到同一个归档根目录的路径，其上一级须为飞牛识别的挂载点 |
| fnos_cli | 本机可执行文件路径，需要支持 file is-mount-point 与 file ls |
| fnos_profile | 已授权的飞牛配置名称 |
| fnos_use_saved_http | 默认 false。仅在确认需要使用已有 HTTP 配置时修改 |

- **比对 HGST** 只读。快速模式按番号、大小和抽样排查，抽样相同的文件标记为疑似重复。可选择完整 SHA-256 核验。
- **整理并归档** 先执行本地整理，再严格查重、逐部复制并读回校验。已整理副本保留在本机。确认重复的影片跳过，同番号不同内容可另存一个版本。中断重试会校验已传部分。
- **登录与隐私**。可用 SSH 密钥或将 SSH 密码保存在 macOS 钥匙串。点「NAS 密码」可以更换或忘记。不要把密码写入配置文件。NAS 会话会通过 SSH 执行随包的 [receiver.py](receiver.py)。本机记录、摘要缓存和配图备份位于应用支持目录。

## 联网与内容

部分资料源面向成人。请在符合当地规定和站点条款的前提下使用，确保有权处理相应媒体及配图。手动搜索或批量匹配会向选定的外部站点发送番号或关键词并请求图片。各站点的访问条件和页面结构可能变化，写入前请核对结果。请勿在公开问题中粘贴私人目录、凭据或未经处理的日志。

## 源码构建与测试

在 Apple 芯片 Mac 上安装近期 Xcode Command Line Tools。界面使用 AppKit 和 SwiftUI，无需常驻 Web 服务。构建只使用仓库内资源和 macOS 工具链。

```sh
git clone https://github.com/yongtongXU/MovieDock.git
cd MovieDock
./package.zsh
open .build/native/MovieDock.app
```

完整自测需要 ffmpeg、ffprobe、Python 3 和图形登录会话。使用临时合成样片和本机模拟接收端，不连接 NAS。默认不会使用钥匙串。

```sh
python3 -B -m unittest discover -s tests
.build/native/MovieDock.app/Contents/MacOS/MovieDock --selftest
```

## 许可证

MovieDock 源码和随附的原创资源使用 [MIT](LICENSE) 许可证。FFmpeg、fnos-cli 等外部工具需单独安装，遵循各自的许可证。发行包不含第三方影片、海报和账户配置。
