# GitHub 首次公开发布清单（v0.3.0）

> 给 ChemistryBus 的操作手册。按顺序做，每步 1-5 分钟。

## 0. 背景须知（为什么有这套流程）

- **发布顺序（2026-11-10 定案）：先递软著、后发 GitHub。**
  登记时选"未发表"，拿到**受理号**（提交后数分钟~数日，不是等证书的
  30-40 工作日）即建立官方时间戳，之后随时可发布。材料在 `docs/copyright/`。
- 本仓库（本地开发仓库）包含**不宜公开**的内容：`HANDOFF.md`（个人背景、
  工作偏好）、`backups/lg-original.bin`（含显示器序列号）、竞品分析文档。
- 因此公开发布走"干净导出"：用脚本把代码复制到一个新目录（自动排除上述
  内容 + 自动扫描检查），在那个目录里建全新的 git 仓库再推送。
- 好处：公开仓库历史 100% 干净，从第一个提交就是"作品"，而不是实验记录。

## 0.5 软著登记（发布前完成，约 40 分钟手动操作）

1. 给 `docs/copyright/软件说明书-draft.md` 补 4 张截图（面板各状态 + 系统
   设置显示器页），转 PDF
2. `docs/copyright/源程序鉴别材料.txt` 转 PDF（44 页全交）
3. ccopyright.com.cn 注册账号 → 照 `申请表填写清单.md` 填表上传缴费
4. 拿到**受理号** → 进入下方第 1 步

## 1. 在 GitHub 上创建空仓库

- 打开 github.com → New repository
- 名称：`RetinaAlchemy`，**不要**勾选任何初始化选项（README/.gitignore/
  License 都不勾，我们本地全有了）
- Public，创建后复制仓库地址

## 2. 导出干净副本并推送

```bash
cd ~/Documents/ZCode/RetinaAlchemy
./scripts/make-public-export.sh ~/Documents/ZCode/RetinaAlchemy-public
cd ~/Documents/ZCode/RetinaAlchemy-public
git init && git add -A && git commit -m "RetinaAlchemy v0.3.0：首个公开发布版本"
git remote add origin git@github.com:ChemistryBus/RetinaAlchemy.git
git branch -M main
git push -u origin main
```

（GitHub 推送需要你本机登录过 GitHub 账号；浏览器登录后可在
Settings → Developer settings 生成 Personal Access Token 当密码用。）

## 3. 打标签，触发自动发布

```bash
git tag v0.3.0
git push origin v0.3.0
```

推送标签后，GitHub Actions 会自动：构建 → 打包 DMG → 挂到 Releases 页。
去仓库的 Actions 页看进度（首次约 5 分钟）。

## 4. 发布页润色

- Release 标题改成 `v0.3.0 — 首个公开发布`
- 描述贴上 CHANGELOG 0.3.0 段落 + 一句话介绍
- 右侧 Settings → Topics 添加：`macos` `hidpi` `display` `menu-bar`
  `swift` `apple-silicon`

## 5. 截图（发布前强烈建议）

拿手机或 macOS 自带截图（⇧⌘4）拍两张：
1. 菜单栏面板展开状态（显示"HiDPI 已解锁 · 共 N 档"）
2. 系统设置显示器页对比（解锁前后分辨率列表）

存到公开仓库的 `screenshots/` 目录，README 里引用（占位处已留好注释，
插入图片后取消注释即可）。

## 6. 后续版本节奏

改代码 → 提交 → 改 CHANGELOG + Info.plist 版本号 → 打 `v0.x.y` 标签推送
→ DMG 自动出炉。

## 已知限制（发布时心里有数）

- **未公证**：用户首次打开需右键 → 打开。想消除提示需注册 Apple 开发者
  计划（¥688/年）做 Developer ID 签名 + 公证——**完全免费不代表不能公证**，
  这是"发布渠道成本"，等用户量起来再花这个钱完全来得及。
- **Mac App Store 上不了**：私有 API 是硬性禁项（FAQ 里已向用户解释）。
- 私有 API 可能随 macOS 大版本更新失效——到时候需要社区一起找新通路，
  这也是开源的价值。
