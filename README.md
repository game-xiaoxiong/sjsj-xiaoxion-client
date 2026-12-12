# 小熊酱登录器

4399《神将世界》登录启动器，**仅支持 Windows**（登录器为 32 位 / ia32）。

## 目录结构

| 路径 | 说明 |
|------|------|
| `ElectronHost/` | **主实现**：Electron 11（Chromium 87）+ 真实 PPAPI Flash 插件 |
| `launcher.ps1` | 启动入口（优先打包版，其次开发树；`auto_test/` 也调用它） |
| `build.ps1` / `build.bat` | 打包入口（根目录，含前置检查+产物校验；转发到 `ElectronHost\build.ps1`） |
| `auto_test/` | Python 自动化脚本（可独立使用） |
| `icon.ico` | 应用图标（打包成 exe 图标） |

## 刷图脚本开发与方法复用

参见 [F3刷图方法与复用说明](F3刷图方法与复用说明.md)：包含赠心、统一目标过滤、10501无双关羽持续I与U二段斩杀、固定/动态活动副本、次数策略、进本结算、协议观察、调用示例及回归测试入口。

## 账号存储位置

账号列表（明文）统一存放在 C 盘 AppData，**不在应用目录下**：

| 文件 | 说明 |
|------|------|
| `%APPDATA%\小熊酱登录器\accounts.json` | 账号列表运行期唯一存储（= `C:\Users\<用户名>\AppData\Roaming\小熊酱登录器\accounts.json`），登录窗的增删改、▲▼排序都读写这里 |
| `%APPDATA%\小熊酱登录器\`（同目录） | 该目录同时存放各账号的 Cookie/缓存（`Partitions\`、`Cache\` 等） |

应用目录下的旧明文种子（`ElectronHost\resources\accounts.json`、`output\accounts.json`）
已全部删除、迁移到上面的位置；若升级时 AppData 还没有账号文件而应用目录仍留有旧种子，
`src/accounts.js` 会自动把它复制到 AppData（一次性迁移）。

macOS 宿主（`MacHost/` Swift + WKWebView + Ruffle、`build.sh`、`AppIcon.icns`、
PPAPI `.plugin` 包）已从本分支移除，需要时见 `mac-master` 分支。

## 构建与运行

需要：Windows 10+（登录器 32 位，x64 系统即可）、Node.js 16+（本仓库用 Node 20 / npm 10 验证）。

```powershell
# 仓库根目录入口（推荐，含前置检查与产物校验）:
.\build.ps1                    # 产物 -> ElectronHost\build\
.\build.ps1 -SkipHook          # 跳过 Hook.as 编译，复用已有 hook.swf
.\build.bat                    # 双击版，日志留在窗口里

# 或直接用 ElectronHost 内的脚本:
cd ElectronHost
npm install          # .npmrc 已固定 arch=ia32（勿删，需与插件同架构）
.\build.ps1          # 或 npm run dist
.\build\小熊酱登录器-win32-ia32\小熊酱登录器.exe
```

产物：

- `ElectronHost\build\小熊酱登录器-win32-ia32\`（含 `resources\flash\pepflashplayer.dll`）
- `ElectronHost\build\小熊酱登录器-Chromium87-Windows.zip`（及仓库根目录同名 zip）

开发树直接跑：

```powershell
cd ElectronHost
npm start
```

### 冒烟测试

```powershell
cd ElectronHost
npm run smoke          # 加载游戏页 32 秒后截图
npm run login-smoke    # 真实账号端到端：ptlogin→cookie→进服→点「开始」→截图
# 打包版：
$env:MAIYATANG_SMOKE=1; ".\build\小熊酱登录器-win32-ia32\小熊酱登录器.exe"
# 也可用参数：".\build\...\小熊酱登录器.exe --smoke"
```

`smoke` 截图写入 `%TEMP%\maiyatang_smoke.png`，`login-smoke` 写入
`%TEMP%\maiyatang_login_smoke.png`（使用账号列表第一个账号，即
`%APPDATA%\小熊酱登录器\accounts.json` 的首条；新机器需先在登录器里添加账号
才能跑 `login-smoke`）。
探针日志见 `%TEMP%\sjsj_win_<uid>_<n>.log`
（`probe[top]`/`probe[game]`/`probe[live]`，`alive:true` 表示 SWF 的
`GetLogoutTip` 已注册且 ExternalInterface 正常）；菜单「帮助 → 查看日志目录」
可直接打开该目录。

## 实现说明

- **内核**：Electron 11.5.0 = Chromium 87.0.4280.141（最后一个原生支持 Flash 的 Chromium）
- **Flash**：真实 Adobe Flash Player **34.0.0.380**（PPAPI / `pepflashplayer.dll`，**ia32**，
  Authenticode 有效，取自本机 `C:\Windows\SysWOW64\Macromed\Flash` 的 Flash 中心版），
  位于 `ElectronHost/resources/flash/`（含 `manifest.json`），打包时经 `--extra-resource`
  进入 `resources\flash\`；主进程通过 `ppapi-flash-path`/`ppapi-flash-version` 注册
- **为什么是本机 380 而不是官方 371**：官方 32.0.0.371（签名校验通过）仍弹版本拦截框，
  把系统时间调到 2020-11 也照弹——门禁与日期无关；早前入库的 x64「371」dll 被改过
  （`HashMismatch`，同样拦截）；x64 插件另弹「请升级至 Flash 大厅版」。
  本机 380 无任何拦截，`smoke` / `login-smoke` / 打包版均验证游戏正常加载
- **登录**：4399 ptlogin HTTP + AES 流程，`src/login-service.js` / `src/crypto-aes.js`
- **验证码**：4399 风控要求验证码时（响应含 `inputCaptcha` + `captcha.do` 图片），
  登录窗弹出验证码对话框——图片取自 `captcha.do`（保留会话 cookie），用户手动输入后
  携带 `sessionId`+`inputCaptcha` 重试，支持「换一张」（`&xx=` 防缓存，同官方页面
  `UniLoginChangPIC`）；错误提示取自响应内 `__errorCallback('...')` 的真实文案
- **游戏加载**：`game.html` 包在 `data:` 全屏 iframe 中（SWF 要求 `self != top`）；
  探针由 `game-preload.js` 注入各 frame（`nodeIntegrationInSubFrames`），日志写到
  `%TEMP%\sjsj_win_*.log`，窗口标题 `小熊酱 [备注]`（账号未保存备注时为
  `小熊酱 [暂未保存]`）
- **窗口**：游戏窗内容区固定 1000x560（`setContentSize`，与 Swift `contentRect` 对等），
  右下角逐窗级联；登录窗置顶（`setAlwaysOnTop`）
- **Cookie**：ptlogin 验证通过后用 `ses.cookies.set` 注入，再跳转 check URL 进入游戏
- **退出**：`logout_tip.js` 的 `onbeforeunload` 在游戏内返回提示语会阻止关闭，Electron
  侧用 `will-prevent-unload` 忽略阻止（与 Swift 宿主"直接关窗"行为对等）；
  `window-all-closed` 不直接退出，退出只由「登录窗关闭且无游戏窗」或菜单退出决定
- **多开**：菜单「文件 → 新开登录（多开）」（`Ctrl+N`）；最后一个游戏窗关闭时自动
  重新弹出登录窗
- **Windows 细节**：`app.setAppUserModelId('com.maiyatang.sjsj')`（任务栏固定/分组）、
  菜单为 Windows 风格（`Ctrl` 快捷键、「帮助 → 关于/查看日志目录」）

## 自动挂机（可选）

`auto_test/` 目录可单独运行：

```powershell
cd auto_test
pip install -r requirements.txt
python run.py
```

## 注意

- **必须 ia32**：Adobe 的 Windows PPAPI 插件只有 32 位（PPAPI 进程内加载不能混架构），
  `.npmrc` 的 `arch=ia32` 与 `build.ps1` 的 `$Arch = 'ia32'` 不要改；
  `node_modules/electron` 需为 ia32 版（`npm install` 按 `.npmrc` 自动装对架构）
- Flash 插件随包内置，运行不依赖系统级 Flash 安装；要换插件可设 `MAIYATANG_FLASH_PATH`
  指向 dll（同目录放对应 `manifest.json`）
- **账号存储**：账号列表以明文保存账号密码，注意本机文件安全；运行期唯一存储为
  `%APPDATA%\小熊酱登录器\accounts.json`（`C:\Users\<用户名>\AppData\Roaming\小熊酱登录器\accounts.json`）。
  应用目录下的明文账号文件已删除并迁移到该位置，详见「账号存储位置」
- 本分支（`win-master`）仅维护 Windows 宿主；macOS 版见 `mac-master`
