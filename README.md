<p align="right"><a href="README.en.md"><img src="https://img.shields.io/badge/English-README-2f81f7?style=flat-square" alt="English"></a></p>

<div align="center">

<img src="docs/icon-128.png" width="96" alt="RetinaAlchemy">

# RetinaAlchemy

**让 Apple Silicon Mac 在所有外接显示器上开启真正的原生 HiDPI**

<p>不糊 · 免 sudo · 不关 SIP · 零残留 · 免费开源 · 中英双语</p>
<p><strong>v0.5.1 — 档位清单与 SwitchResX 同规则 · 开机恢复更稳、不再丢设置 · 系统助手</strong></p>

<p>
  <a href="https://github.com/ChemistryBus/RetinaAlchemy/releases"><img src="https://img.shields.io/github/v/release/ChemistryBus/RetinaAlchemy?color=blue&cacheSeconds=300" alt="release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-yellow.svg" alt="MIT"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-lightgrey" alt="macOS 13+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-blue" alt="Apple Silicon">
</p>

</div>

---

**一句话**：苹果对 Apple Silicon Mac 的**所有外接显示器** HiDPI 支持都很吝啬——非 4K 屏完全不给，4K 屏也只给标准档、不管亮度。RetinaAlchemy 让 macOS 重新识别显示器，解锁**系统原生渲染管线**的全部 HiDPI 档位，并把它变成装完就不用管的事。

## 它是什么

不是虚拟屏，不是镜像缩放，也不改任何系统文件。它通过 IOKit 的 IOAVService 接口在运行时递交"虚拟 EDID"（内容就是**显示器自己的原始数据**，零伪造），macOS 随即把这块屏按高分屏对待——渲染走的是和 Retina 内建屏**完全相同的原生管线**。

**它解决的核心痛点**：BetterDisplay 能给高分界面但靠镜像缩放（糊）；SwitchResX 官方文档自认在 Apple Silicon 上 HiDPI 仅限 4K 外接屏；老办法（EDID override 文件）在 Apple Silicon 上已被系统封死。RetinaAlchemy 是目前**唯一在 Apple Silicon 上为所有外接屏提供原生管线 HiDPI 管理**的免费开源方案——非 4K 屏解锁完整 HiDPI，4K 屏获得亮度控制与显示自动化。

**它不是什么**：不是虚拟镜像工具（不发糊但也不走镜像路线）；不修改任何系统文件（系统助手只做运行时注入）；不管理内建屏（Retina 屏本来就有完整 HiDPI）；不联网、不收集任何数据。

## 功能

- **一键解锁 HiDPI**：解锁前自动备份显示器 EDID，还原 = 重启或一键按钮，零残留
- **后台自动值守**：开机、插线、睡眠唤醒后自动解锁并恢复你记住的档位（LaunchAgent，用户级，无 root）；
  你添加的档位在系统还没建好档位表时会耐心等待并自动重试，**任何情况下都不会删掉你的设置**
- **档位记忆**：按显示器序列号记住你选的档位，换线、换显示器互不干扰
- **清单 = 实际分辨率**：菜单里的每个数字就是界面实际大小（"看起来像多少"），与 SwitchResX 的清单
  同一规则：HiDPI（Retina）档带「HiDPI」标记，普通档一并列出；最高到显示器能显示的最大分辨率
  （如 4K 输入的 2K 屏为 3840×2160），超出的档不列；同一尺寸的多个刷新率收在子菜单里
- **系统助手（可选）**：系统本来不提供的档位（如 1920×1200 屏的 HiDPI 1600×1000），可由内置的
  系统助手生成——安装时输一次开机密码，不常驻内存，取消勾选即彻底移除
- **外接屏亮度控制**：VESA DDC/CI 标准（USB-C/DP 连接的显示器），滑条调节 + 唤醒自动恢复
- **多屏定点管理**：多显示器环境逐屏注入、逐屏记忆，互不波及
- **程序化自检与修复**：一键体检全部外接屏，发现问题自动修复
- **双语界面**：中文 / English，可跟随系统或手动切换
- **命令行工具**：`gen-edid`（EDID 解析/变体/亮度）、`force-edid`、`set-mode` 等全套诊断工具

## 安装

需要 **Apple Silicon Mac**（Intel 不支持，见 FAQ）和 macOS 13+。

前往 [Releases 页面](../../releases) 下载最新版的 `RetinaAlchemy-x.y.z.dmg`，打开后把 App 拖进「应用程序」文件夹。

> 首次打开若提示"无法验证开发者"：右键点击 App → 打开（仅需一次）。

## 30 秒开始

1. 菜单栏出现显示器图标，点开面板
2. 外接屏若显示"只有 1 倍像素档"，点 **「解锁 HiDPI」**（屏幕黑闪 1-2 秒属正常重新协商）
3. 在 **「切换清晰度档位」** 里选你喜欢的档位——会自动记住
4. 设置区打开 **「后台自动解锁」**——之后开机、插线全自动
5. 想要系统没有的档位：勾选 **「系统助手」**（输一次开机密码），在卡片里点「添加系统没有的档位」

**还原一切**：面板点「还原显示器原始身份」，或直接重启。卸载 = 取消勾选「系统助手」与「后台自动解锁」（会弹一次密码，助手文件随之删除）+ 删 App + 删 `~/Library/Application Support/RetinaAlchemy/`。

## 技术原理

1. macOS 判断"这块屏配不配 HiDPI"，依据是显示器开机自报的 **EDID**（显示器的身份证）
2. Apple Silicon 的显示协商由 **DCP 协处理器**负责——往系统目录放 EDID override 文件的老办法在这里完全失效（本应用因此仅支持 Apple Silicon；Intel Mac 无 DCP，传统 EDID override 方案在那里依然有效）。
3. RetinaAlchemy 用 IOKit 的 `IOAVServiceSetVirtualEDIDMode` 递交"虚拟身份证"（显示器自己的原始数据），macOS 即解锁全部 HiDPI 档位，**渲染走原生管线**
4. 注入只存在于内存——所以**开机自动重注入**是本工具的核心功能之一

```
【不装 RetinaAlchemy：非 4K 屏】

  显示器
    │  上报 EDID（1920×1200，"我是普通屏"）
    ▼
  DCP（Apple Silicon 的显示协处理器）
    │
    ▼
  macOS：只给 1x 档位 → 字放大就是模糊

【装了 RetinaAlchemy】

  显示器
    │  上报 EDID
    ▼
  RetinaAlchemy 递交"虚拟 EDID"（内容 = 显示器自己的原始数据）
    │
    ▼
  DCP 重新把这块屏识别为"高分屏"
    │
    ▼
  macOS：给出全部 HiDPI 档位（以及你添加的档位）
    │
    ▼
  按 2 倍像素绘制，再缩放到面板
  （与 Retina 内建屏同一条渲染管线 → 字大且清晰）

  注：注入只存在于内存，重启即失效 —— 所以 RetinaAlchemy 会在开机、插线后自动重做，
      并把你记住的档位恢复回来
```

想要系统本来不提供的档位时，多走一步系统助手：

```
【想要系统本来不提供的档位】

  你在菜单里点"添加系统没有的档位"
    │
    ▼
  RetinaAlchemy 生成一份"改过首选时序"的 EDID
    │
    ▼
  系统助手（管理员身份；按需唤起，不常驻）
    │  以 root 身份递交
    │  注：普通身份递交同样的内容会被系统无视
    ▼
  macOS 重建档位表，新档位出现
    │
    ▼
  RetinaAlchemy 核对档位确实出现 → 切过去并记住
    │
    ▼
  重启 / 重插后自动恢复
```

## 技术边界

- macOS 默认隐藏 HiDPI 档位，枚举必须带 `kCGDisplayShowDuplicateLowResolutionModes` 选项
- 离开"原生最高清档"数秒后，macOS 会重建档位表——应用会提示并自动恢复你的选择
- 虚拟 EDID 的档位不能交给 macOS 自带的"记住分辨率"机制（重放时会被错认成 1x）——档位记忆由应用自己管理
- **档位空档**：苹果的档位生成算法不为部分 16:10 面板生成全部中间档（如 1920×1200 面板的 1600×1000 档）——这是平台黑盒限制，同类工具同样受制。v0.5.0 起可用内置**系统助手**自行添加（需输一次开机密码）；也可继续用 SwitchResX 创建，RetinaAlchemy 同样**自动记住并管理它**
- **亮度控制**：VESA DDC/CI 标准通道；USB-C / DisplayPort 连接的显示器支持，**HDMI 连接在 Apple Silicon 上通常不透传 DDC**（行业通病，非本应用缺陷）

## 常见问题 FAQ

**Q: 安全吗？它到底改了什么？**
注入只存在于内存：不改系统文件、不装内核扩展、不需要 sudo、不关 SIP。还原 = 点一下按钮或重启。卸载 = 删 App + 一个配置目录。

**Q: 为什么不在 Mac App Store 上架？**
App Store 禁用私有 API，而 Apple Silicon 的 HiDPI 解锁只能通过私有 API 实现（同类工具的共同处境）。本项目走 GitHub / 官网分发，**永远免费**。

**Q: 和 BetterDisplay 的区别？**
BetterDisplay 靠"虚拟屏 + 镜像缩放"，画面发糊；RetinaAlchemy 原生渲染，画质与 Retina 内建屏同机制。此外本应用免费开源、中英双语、专注显示清晰度管理。

**Q: 和 SwitchResX 的关系？**
互补而非竞争。v0.5.0 起 RetinaAlchemy 自带系统助手，可添加系统没有的档位并自动恢复；SwitchResX 创建的自定义档位同样会被**自动识别并记住**，纳入统一的自动化管理。你也可以只用 RetinaAlchemy——标准 HiDPI 档位的解锁与切换不依赖任何第三方工具。

**Q: 我的显示器是 2K/1080p/4K，可以用吗？**
可以——实测覆盖 1920×1200、2560×1440 面板。非 4K 屏是主场景（完整解锁 HiDPI）；4K 屏原生已有 HiDPI，本应用提供**亮度控制、档位记忆与自动化**。

**Q: Intel 芯片的 Mac 能用吗？**
不能。Intel Mac 的显示协商不走 DCP 协处理器，本应用的核心接口不存在。Intel 用户请使用传统 EDID override 方案（如 one-key-hidpi）——那条路在 Intel 上依然有效。

**Q: 会弄坏我的显示器吗？**
注入的是显示器自身的 EDID（内容零修改），注入前自动备份。万一异常：重新插拔视频线即完全恢复。

## 免责声明

本项目按"现状"提供，不附带任何担保。`IOAVServiceSetVirtualEDIDMode` 为未公开文档的 API，可能随 macOS 更新改变或失效。本项目与 Apple Inc. 无任何关联。使用风险由使用者自行承担。

## 开发

```bash
make          # 构建全部（App + CLI 工具）
make app      # 只构建菜单栏 App
make tools    # 只构建命令行工具
make clean    # 清除编译产物
```

```
app/Sources/RetinaAlchemy/    SwiftUI 菜单栏应用（界面 + 核心逻辑）
app/Sources/CAVService/       IOKit API 桥接声明（C 头文件）
tools/                        命令行工具源码
docs/                         技术调研与文档
scripts/                      图标 / 发布辅助脚本
```

欢迎 Issue 与 PR；提交请遵循现有代码风格。

## 开发致谢

本项目的核心开发与调试由 **ZCode**（GLM 驱动的编程智能体）协作完成——从技术验证、逆向式实验设计到工程实现与发布，均为人机结对产出。

## License

[MIT](LICENSE) © 2026 ChemistryBus
