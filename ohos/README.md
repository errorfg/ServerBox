# ServerBox for HarmonyOS NEXT

这是同一份 Flutter 应用的 ARM64 手机和平板构建。包名为 `com.errorfg.serverbox`，最低兼容 API 17。版本名和构建号取自根目录的 `pubspec.yaml`。HAP 在本地生成，未接入其他平台的发布流程。

## 在 Apple Silicon Mac 上构建

需要 DevEco Studio（含 HarmonyOS SDK、NDK 和命令行工具）、Git、rsync、jq、uv、CMake、Rustup、支持自动下载工具链的 Go，以及能运行 Linux amd64 容器的 Docker。首次构建需要联网拉取依赖。命令从仓库根目录执行。

```sh
git submodule update --init --recursive
mkdir -p build/harmony
git clone --depth 1 --branch 3.50.0+ohos-0.0.1-pre \
  https://gitcode.com/CPF-Flutter/flutter_flutter.git build/harmony/flutter-ohos
build/harmony/flutter-ohos/bin/flutter precache --ohos
rustup toolchain install 1.100.1 --profile minimal --component rustfmt \
  --target aarch64-unknown-linux-ohos
ohos/build.sh
```

如果 SDK 位置不同，用 `ohos/build.sh /absolute/path/to/flutter-ohos /absolute/path/to/DevEco-Studio.app/Contents`。使用 CPF-Flutter 的上述标签（`6a06546f57`，Dart 3.14.0）。浅克隆开发分支可能使 Flutter 判断版本为 `0.0.0-unknown`。Rust 版本跟随 `crates/sbm_ffi/rust-toolchain.toml`。

脚本在 `build/harmony/out/` 输出 `ServerBox-<版本>+<构建号>-unsigned.hap`。安装前须用匹配包名、设备和剪贴板 ACL 的调试描述文件签名。签名材料保留在本机签名工具中。安装已签名包后可用 DevEco 的 hdc 启动。

```sh
hdc install -r /absolute/path/to/ServerBox-signed.hap
hdc shell aa start -a EntryAbility -b com.errorfg.serverbox -m entry
```

## 构建时发生了什么

- `tool/prepare.py` 把源码同步到 `build/harmony/app`，在那里合并 `pubspec_ohos.yaml`。构建目录随时会被覆盖。修改代码时应编辑仓库原件。常规 Flutter 项目、子模块、其他 SDK 的 pub 缓存均不打补丁。
- `tool/native.sh` 使用 NDK 的 clang 和 Rust 的 `aarch64-unknown-linux-ohos` 目标。SQLite 使用 Cargo 锁定的 SQLite3 Multiple Ciphers 源码，和 Agent 数据库共用同一来源。NDK 缺少的 `explicit_bzero` 由本地兼容头提供。QuickJS 用 bindgen 生成目标平台的绑定。Go 的用户态 Tailscale 库用 OHOS 编译器和 sysroot 做外部链接。
- Flutter OH 的构建钩子仍将目标传为 Linux。`tool/bundle.dart` 只登记预先交叉编译的库，避免下载 glibc 库。桌面窗口组件和 Hive 的可选 CRC 加速器不参与鸿蒙构建。仓库内置的 Wasm 插件沿用固定容器和原有签名校验。
- `tool/adapt.py` 在构建副本中将 OHOS 列为移动平台，并补齐界面库和终端插件的枚举分支。`tool/platforms.yaml` 按包版本和源码行校对。依赖升级后若脚本报错，应对照新版本和 Flutter OH 自带的组件重新选择分支。官方 Flutter 不需要识别 `TargetPlatform.ohos`。
- HAP 打包会漏掉隐藏目录中的资源。`tool/adapt.py` 将内置帮助复制到 `assets/builtin_skills/serverbox-help/` 并改写 Flutter 资源声明，保留原同步记录 ID。`tool/verify.py` 逐项核对资源清单、成品 HAP 和原文件，避免新设备在恢复内置技能时中断。
- `tool/verify.py` 核对包名、版本、入口资源、权限、插件内容以及 HAP 中实际的 ELF 架构、动态依赖、未解析符号和关键导出。宿主的端到端验证仍需真机。

## 系统集成与限制

- 数据库密钥和密码经 `flutter_secure_storage` 通道读写 HarmonyOS Asset Store。设备首次解锁后才可读取。本地数据延续 ServerBox 原有的加密存储和恢复逻辑。
- 文件选择、系统分享、网络变化、路径、偏好设置、外部链接、生物识别和屏幕常亮使用鸿蒙插件。分享服务器及 Tailcat 二维码由系统 Scan Kit 识别。终端粘贴和远程桌面读取剪贴板需 `ohos.permission.READ_PASTEBOARD`，还需用户在前台授权。
- 此版本使用应用沙箱和远端终端。未启用本机 Shell、Android 的 proot、iOS 的 iul、桌面托盘、动态切换图标和 Android 前台服务。应用退到后台后，系统可能挂起网络连接。
- 安装验证应包含一次覆盖安装和冷启动，检查加密数据库能重新打开。建议再用测试端点验证 SSH 主机指纹确认、终端输入、SFTP 读写和状态刷新。仅有 HAP 文件不能证明这些步骤可用。

## 桌面服务卡片

打开 ServerBox 完成服务器同步，确认设备能直连 Monitor。长按桌面图标，打开「服务卡片」，两种卡片都提供 2×2 和 2×4 尺寸。

- **服务器状态** 添加后在卡面选择固定主机或「全部汇总」。点标题可重新选择。固定主机按服务器 ID 保存，排序变化不影响选择。删除该主机后回到选择页。
- **最高占用** 比较在线主机当前的 CPU、内存和磁盘使用率，展示最高百分比所在主机的全部指标，底部标出胜出项。并列时按服务器列表顺序选择。

2×2 显示 CPU、内存、磁盘和累计收发流量。2×4 还显示近三小时的趋势，网络双线表示收发速率。点右上角刷新，点读数打开应用。卡片请求系统每 30 分钟刷新，实际时机由系统调度。离线时保留最近一次成功读数和采样时间，旧值不参与汇总或排名。

汇总与排名只统计本次返回读数的主机，底部显示在线数和已配置的 Monitor 主机数。汇总按逻辑核数加权计算 CPU，未报告核数的主机不参与 CPU 加权。内存和磁盘分别用已用量之和除以容量之和，网络收发分别相加。趋势按 Monitor 的时间桶对齐，历史权重取本次读数里的核数和容量。应用内服务器总览仍按主机数平均计算 CPU。

卡片复用应用内的首条直连 Monitor 路由，支持系统信任的 HTTPS，保留集中采集器的主机路径。跳板、明文 HTTP 和自定义证书指纹不适用于卡片。应用向 Monitor 申请只读凭据并保存到系统 Asset Store。桌面仅接收显示数据。卡片不会建立 SSH 连接。若提示更新凭据，连接相应网络后打开应用。

运行卡片逻辑测试时，将 OpenHarmony SDK 路径传给以下命令。

```sh
node ohos/tool/monitor_card_test.cjs /path/to/sdk/default/openharmony
```

## 终端回归测试

这版 Flutter OH 在硬件回车后还会派发一个换行文本。终端已经发出 CR，若再次转发 LF，远端会收到两次提交。`tool/terminal.py` 只在处理了硬件回车后，对紧跟的一次 LF 去重。软键盘的“完成”仍走独立的输入法动作。

完成一次构建后，在新的终端从仓库根目录执行以下命令。测试使用鸿蒙构建副本及其界面包。涉及 Rust 的终端会话测试还需要为 Mac 编译的动态库。

```sh
rustup run 1.100.1 cargo build --locked -p sbm_ffi --target-dir build/harmony/app/target
cd build/harmony/app
../flutter-ohos/bin/flutter test --no-pub ohos/tool/terminal_test.dart \
  test/unit/terminal/{terminal_platform,virt_key_semantics,terminal_session,virtual_keyboard,virt_key_order,session_registry,terminal_reconnect_coordinator}_test.dart \
  test/unit/server/server_share_qr_test.dart
```

已在 HarmonyOS 真机验证首次启动、覆盖安装后重新打开加密数据库、SSH 首次信任及主机密钥变化提示、自动重连、服务器状态刷新、软键盘和硬件按键交替输入，以及通过 SFTP 打开、编辑、保存、重新读取文本文件。测试端点为 USB 转发到本机的临时 Alpine 容器。
