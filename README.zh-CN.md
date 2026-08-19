# Fan RPM

[English](README.md)

Fan RPM 是一个小巧、只读的 macOS 菜单栏应用，用于显示 Mac 散热风扇的实际转速。

## 功能

- 每 2 秒读取一次实际风扇转速。
- 菜单栏保持紧凑：单风扇显示为 `2500`；双风扇在同一状态项中上下两行显示。展开菜单与提示仍保留本地化数值和 `RPM` 单位。
- 明确区分 `0`（风扇报告停转，低负载时可能正常）和 `—`（转速不可用）；展开菜单与提示会显示 `RPM` 单位。
- 使用原生 macOS 菜单、SF Symbols、本地化数字格式和 VoiceOver 标签。
- 支持英文和简体中文，自动跟随 macOS 语言偏好。
- 可通过苹果的 `SMAppService` 接口设置登录时打开。
- AppleSMC 暂时不可用时会自动重新连接。
- 不写入 SMC，不调节风扇，也不修改系统散热策略。
- 无网络、无统计分析、无特权后台服务，不需要管理员权限。

## 系统要求

- macOS 13 或更高版本
- 至少有一个散热风扇的 Mac
- 从源码构建需要 Apple Command Line Tools

Fan RPM 已在运行 macOS 26 的 14 英寸 M3 MacBook Pro（`Mac15,3`）上测试。SMC 读取器也支持 Apple Silicon 的 `flt ` 和 Intel 的 `fpe2` 转速格式，但项目尚未在其他机型上验证。

## 构建

```sh
chmod +x build.sh
./build.sh
```

应用输出在 `build/Fan RPM.app`，默认使用 ad-hoc 签名。如果 Gatekeeper 阻止首次打开，可在 Finder 中右键应用并选择“打开”。

为了可靠注册“登录时打开”，请使用稳定的开发或发布证书签名，并先将应用安装到 `/Applications`：

```sh
CODE_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./build.sh
ditto "build/Fan RPM.app" "/Applications/Fan RPM.app"
open "/Applications/Fan RPM.app"
```

直接从 `build/` 启动的 ad-hoc 签名版本可能无法被 Service Management 框架发现。

执行一次只读传感器测试：

```sh
./build/Fan\ RPM.app/Contents/MacOS/FanRPMMenu --once
```

输出只读 SMC 诊断信息：

```sh
./build/Fan\ RPM.app/Contents/MacOS/FanRPMMenu --diagnose
```

## 工作原理

Fan RPM 通过 IOKit 打开 `AppleSMC` 服务，并读取：

- `FNum`：风扇数量
- `F0Ac`、`F1Ac` 等：实际风扇转速

应用只实现 SMC 读取路径。源码中没有写入命令、风扇曲线、手动模式或特权服务。

## 隐私

Fan RPM 完全在本机运行，不连接互联网、不收集统计信息，也不存储传感器历史记录。

## 致谢

AppleSMC 协议结构和数据解析参考了 MIT 许可的 [MacFanControl](https://github.com/raminsharifi/MacFanControl) 项目及更早的开源 SMC 研究。

## 许可证

[MIT](LICENSE)
