# MacClean — macOS 空间透镜清理工具

一个原生 Swift + SwiftUI 编写的 macOS 磁盘空间分析与清理工具，提供类似 CleanMyMac「空间透镜 (Space Lens)」的可视化气泡图与目录树交互。

## 核心特性

- **空间透镜 (Space Lens)**：左侧目录/文件大小排行列表 + 右侧比例气泡图，支持悬停联动高亮、点击下钻、面包屑导航与快速返回上级。
- **安全的软链接 (Symlink) 处理**：
  - 扫描全程基于 POSIX `lstat` + `readlink`，**绝不跟随软链接递归**，彻底避免软链接环路导致的死循环与空间重复统计。
  - 在列表和气泡中显式标注「软链接」或「失效软链接」及指向目标路径 (`→ target`)。
  - 删除软链接时仅移除链接本身 (`unlink`)，绝不影响目标文件或目录。
- **按需请求管理员 (Root) 权限**：
  - 扫描遇到无权限目录 (`EACCES` / `EPERM`) 时自动标注「需 Root 权限」，点击目录或右上角「Root 扫描」按钮即可唤起 macOS 原生管理员授权弹窗（支持触控 ID / 密码）进行提权扫描并回填目录树。
  - 删除受保护文件失败时自动提示并按需请求管理员权限完成「移至废纸篓」或「永久删除」。
- **精准容量统计与安全防护**：
  - **硬链接去重**：基于 `(st_dev, st_ino)` 对硬链接去重，避免重复统计占用。
  - **同卷保护**：自动识别跨卷挂载点 (`/Volumes` 等) 及 macOS firmlink 重复挂载 (`/System/Volumes/Data`)，防止重复统计。
  - **系统关键路径保护**：禁止误删 `/`、`/System`、`/Users`、当前用户主目录等核心路径。
- **快速扫描预设**：内置主目录、下载、用户缓存、应用数据、Xcode DerivedData、Homebrew、Docker、日志及整个磁盘入口。
- **风扇与多阶段温控 (AppleSMC)**：
  - 实时读取风扇转速与 CPU/GPU/SoC 温度（支持 Apple Silicon M1–M4 及 Intel Mac）。
  - 支持「系统自动」、「手动定速」、「一键满速」及**自定义多阶段温度区间**（如 ≤50°C、50–60°C、60–72°C、72–84°C、>84°C 超温兜底），可自由增删区间，支持阶梯分段 / 平滑过渡与降温滞回防抖。
  - 会话内仅需一次管理员授权，退出应用或异常崩溃时自动恢复 macOS 原生温控。

## 运行与打包

### 1. 运行单元测试
```bash
./scripts/run_tests.sh
```
（如本机 CommandLineTools 环境完整，也可以直接运行 `swift test`）

### 2. 打包并运行 `dist/MacClean.app`
```bash
./scripts/bundle_app.sh
open dist/MacClean.app
```
