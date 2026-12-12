# 安全与隐私说明 / Security & Privacy

## 隐私承诺

- **不联网**：应用与全部工具没有任何网络访问代码（无 URL loading、无 socket）
- **不收集数据**：无遥测、无埋点、无上报。所有配置只存在本机
  `~/Library/Application Support/RetinaAlchemy/`
- **无权限扩张**：不申请屏幕录制、辅助功能、完全磁盘访问等任何敏感权限
- **卸载 = 删除文件夹**，无 LaunchDaemons（root 级）、无内核扩展

## 改动范围（技术边界）

- 全部显示器操作通过 IOKit 的 IOAVService 接口在**用户态**完成：
  不写任何系统文件、不装 kext、不需要 sudo
- 注入内容 = 显示器自身的原始 EDID（内容零修改），仅存在于内存
- 还原方式：应用内按钮 / 重新插拔视频线 / 重启，三者任一即完全还原

## 静态检查

- ObjC 桥接层（`tools/ra-bridge.m`，安全敏感面）通过 `clang --analyze`
  静态分析：零告警
- Swift 层编译警告清零（`-Wall` 等价检查通过）
- 后台代理为用户级 LaunchAgent（`~/Library/LaunchAgents/`，无 root），
  每 60 秒运行一次单次检查，无事可做时瞬间退出

## 已知暴露面（诚实清单）

- 使用未公开文档化的 IOKit API（`IOAVServiceSetVirtualEDIDMode`）——
  这是解锁非 4K HiDPI 的唯一可行路径，也是本类工具的共同暴露面
- EDID 备份文件包含显示器序列号，仅存于本机用户目录，不外发

## 安全审计记录（2026-11-08 发布前审计）

| 审计项 | 方法 | 结果 |
|---|---|---|
| 网络 API | 全源码 grep（URLSession/socket/CFNetwork/http 等全模式） | **零命中** |
| 第三方依赖 | 全部 import 清单核对 | **仅系统框架，零第三方**（供应链零风险） |
| 后台代理行为 | 二进制 strings 审计 | **无任何网络痕迹** |
| 代码签名 | codesign -dv | ad-hoc，标识符正确 |
| 全量构建 | make clean && make | 零错误零警告 |
| 烟测 | selftest / agent / doctor | 全部通过 |

## 扫描方式（可复现）

```bash
xcrun clang --analyze tools/ra-bridge.m   # ObjC 桥接层静态分析
make                                       # 全量构建（零警告）
codesign -dvv build/RetinaAlchemy.app      # 签名与完整性查看
```
