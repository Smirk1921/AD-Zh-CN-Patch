# 《反物质维度》简体中文汉化补丁（0.3.15 社区热修版）

这是适用于 Steam 版《Antimatter Dimensions》（游戏版本 11.5，Build 16370635）的便携简体中文汉化补丁。

本仓库在上游 0.3.2 补丁的基础上，对遗漏翻译做了一次系统性的整理与修复（详见下文[本仓库的工作](#本仓库的工作)）。补丁包含中文文本、中文字体和安装/卸载工具；无需安装 Node.js、Python 或其他软件，也不需要联网。

补丁版本号（`0.3.15`）与本仓库的 payload 修订绑定：安装器把「版本号相同」视为「payload 相同」，因此每次改动 `payload/zh-cn-catalog.js` 都会递增此版本号，这样已装旧版的用户直接双击 `Install-Chinese.cmd` 即可自动升级。

**本仓库不包含、也不分发任何游戏本体文件**；安装器仅替换游戏目录中的 `resources/app.asar`，并会先校验游戏版本与原文件哈希。

## 鸣谢与内容来源

本补丁的译文并非从零翻译，其来源链条如下，在此向所有贡献者致谢：

- **百度贴吧社区**：部分译文来自百度贴吧社区已有的《反物质维度》汉化结果（安卓版中文翻译），是最早的社区翻译基础；
- **aquamarine309/ADChinese**（MIT）：上游 0.3.2 补丁的译文与运行时框架整理自该项目，其在安卓版社区汉化的基础上做了大量校对、润色与补充翻译；
- **《反物质维度》游戏本体**：IvarK 等（MIT）；
- **霞鹜文楷字体**：LXGW（SIL OFL 1.1）。

完整的第三方许可文本见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 与 `payload/fonts/OFL.txt`。

## 与其他汉化包的关系

Steam 版的汉化并不只有本仓库，按谱系区分：

| 项目 | 方式 | 与本仓库的关系 |
| --- | --- | --- |
| [aquamarine309/ADChinese](https://github.com/aquamarine309/ADChinese) | 网页版源码内汉化 | 本补丁译文的**上游**（见上文致谢） |
| [TheNotoBarth/antimatter-dimensions-steam-zh](https://github.com/TheNotoBarth/antimatter-dimensions-steam-zh) | Steam 源码级重编译 | 以本仓库 0.3.7 的翻译目录为译文来源，已在 `THIRD_PARTY_NOTICES` 中署名；与本补丁**互斥** |
| [Counting777Stars/fwz](https://github.com/Counting777Stars/fwz) | 预构建 `app.asar` 一键替换 | 独立谱系，目标同为 Steam 版；与本补丁**互斥** |
| [oooo0h/antimatter-dimensions-zh](https://github.com/oooo0h/antimatter-dimensions-zh) | GitHub Pages 网页版 | 使用本仓库 Round 7 的 payload 快照（不含 0.3.3 之后的修正），与本地安装无关 |
| [mushduck/ADEChinese](https://github.com/mushduck/ADEChinese) | 《终局》模组的硬编码汉化 | 不同游戏版本，不能用于 Steam 版 |

同一份 `resources/app.asar` 只能被一个补丁占用：

- 本安装器会识别上述项目的产物。若当前是源码级汉化（含 `stylesheets/zh-cn.css` 且没有本补丁的 `js/zh-cn-catalog.js`），会提示先还原英文；若对方在 `resources` 下留有**哈希与受支持原版完全一致**的备份（`app.asar.zh-cn-orig.bak`、`app.asar.bak`），安装器会直接采用该备份重建，无需手动“验证游戏文件完整性”。
- 反向迁移（先装本补丁、再装其他汉化）时，请先运行 `Uninstall-Chinese.cmd`。部分安装器会把当前 `app.asar` 当作“英文原版”备份，导致其“还原英文”实际还原成中文。

## 本仓库的工作

在上游 0.3.2 补丁的基础上，本仓库于 2026 年 9 月至 12 月对遗漏翻译做了一次系统性的整理与修复，仅修改 `payload/zh-cn-catalog.js`（翻译目录），运行时脚本 `zh-cn-runtime.js` 保持不变：

| 项 | 上游 0.3.2 | 本仓库 | 增量 |
| --- | --- | --- | --- |
| 精确词条 | 4,816 | 5,722 | +906 |
| 模式规则 | 1,084 | 1,551 | +467 |
| 碎片规则 | 17 | 32 | +15 |

主要工作可归为几类：

- **补翻遗漏文本**：依据游戏源码与 source map 还原出的文本模板，批量补译帮助页、新闻、设置、弹窗、成就说明中缺失的条目。
- **修复运行时拼装字符串**：针对目录里没有的、由多个模板或格式化函数拼接出来的文本（挑战名、维度序数、枚举句、开关状态、价格与效果值等）补充词条和捕获规则。
- **修正节点形状与优先级**：按实际渲染出的文本节点形态重写规则；清理过宽的通用规则，避免遮蔽更精确的翻译。
- **统一术语与修正旧译文**：如「时间之理」「空间之理」「永恒挑战」等术语的全目录统一。

### 安装器与兼容改动

- **第三方汉化包识别（0.3.8）**：能区分源码级汉化与预构建 `app.asar` 一键包，并在能找到已验证原版备份时直接迁移。
- **保留玩家脚本（0.3.8）**：升级时保留 `index.html` 中玩家自行添加的 `<script src>` 标签。
- **字体体积优化（0.3.8）**：霞鹜文楷由 25.4 MB TTF 转为 8.5 MB WOFF2，字符集不变。
- **断开磁盘兼容（0.3.9）**：修复 Steam 库位于未连接磁盘时安装器直接崩溃的问题（[issue #1](https://github.com/Smirk1921/AD-Zh-CN-Patch/issues/1)）。

### 兼容性说明

- 本包 `payload/zh-cn-catalog.js` 与上游 0.3.2 的哈希不同。已安装上游 0.3.2 的用户请先运行上游的 `Uninstall-Chinese.cmd` 还原原版，再安装本包。
- 从本仓库旧版升级：直接双击 `Install-Chinese.cmd`，安装器会从已验证的原版备份重建。**注意**：重建基于原版 `app.asar`，若另行安装了修改 `app.asar` 的 Mod（如 HoldKeys 长按 Mod），升级后需重新安装该 Mod（顺序：先汉化，后其它 Mod）。
- 游戏更新后请先运行 `Check-Patch.cmd` 查看状态，等待适配版本，不要手动替换 `app.asar`。

## 安装

1. 完全退出游戏。
2. 可先核对压缩包 SHA-256（Windows：`Get-FileHash .\AD-Zh-CN-Patch.zip -Algorithm SHA256`；Linux：`sha256sum AD-Zh-CN-Patch.zip`），并与 Release 页面提供的值比较。
3. 解压整个汉化包，不能直接在压缩包内运行。
4. Windows 双击 `Install-Chinese.cmd`；Linux / SteamOS 运行 `./Patch.sh`。
5. 看到安装成功提示后，从 Steam 启动游戏。

安装器会读取 Steam 的库配置，因此游戏安装在默认目录、其他磁盘或自定义 Steam 库时都无需修改脚本。只找到一份受支持的游戏时，安装器会直接显示该目录并请你确认；未找到或找到多份时，会提示选择包含 `Antimatter Dimensions.exe` 的游戏目录。游戏目录没有写入权限时，才会请求管理员权限（Windows 管理员授权窗口 / Linux `sudo`）。

便携版或非常规路径的 Steam 未被自动发现时，Windows 可将 Steam 根目录（其下应有 `steamapps` 文件夹）拖到 `Install-Chinese.cmd` 上，Linux 可作为参数传给 `./Patch.sh`。也支持传入下列任一位置：

- 《反物质维度》游戏目录；
- `Antimatter Dimensions.exe`；
- 游戏目录下的 `resources` 文件夹或 `resources/app.asar`；
- Steam 库根目录、其 `steamapps` 文件夹或 `steamapps/common` 文件夹。

一次只能指定一个位置。安装器仍会校验 Steam App ID、Build ID、游戏版本和 `app.asar` 哈希；路径正确但版本不受支持时，不会强行安装。

如果希望通过命令行指定位置，可在汉化包目录打开 PowerShell (Windows) / Bash (Linux / SteamOS)：

```powershell
# Windows (PowerShell)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Patch.ps1 -Action Install -GameRoot "D:\SteamLibrary\steamapps\common\Antimatter Dimensions"
```

```bash
# Linux / SteamOS
./Patch.sh install "/path/to/SteamLibrary/steamapps/common/Antimatter Dimensions"
./Patch.sh install --steam-root "/path/to/Steam"
```

同一用户一次只管理一份游戏副本。电脑中有多份《反物质维度》时，请在提示中明确选择目标。

## 检查与卸载

- 只读检查当前状态：Windows 双击 `Check-Patch.cmd`；Linux 运行 `./Patch.sh check`。
- 校验备份并恢复原版：Windows 双击 `Uninstall-Chinese.cmd`；Linux 运行 `./Patch.sh uninstall`。
- 检查或卸载时，同样支持将游戏目录、游戏 EXE、`resources/app.asar` 或 Steam 库根目录拖到对应 `.cmd` 文件上，或作为参数传给 `./Patch.sh`。

原版备份和安装状态保存在：

```text
Windows: %LOCALAPPDATA%\AntimatterDimensionsZhPatch
Linux:   ${XDG_DATA_HOME:-~/.local/share}/AntimatterDimensionsZhPatch
```

备份不放在游戏目录内，因此 Steam 验证文件、覆盖安装或删除汉化包后仍可用于卸载。卸载器只会恢复它亲自安装且哈希完全匹配的文件，不会覆盖未知版本。

## 汉化范围

补丁覆盖主要界面、设置、挑战、成就说明、时间研究、天神内容、帮助页、商店/云存档提示及新闻文本。为避免破坏脚本，自动机代码关键字、存档数据、内部标识符和 URL 保持原样。

普通与隐藏成就的原始图片内含英文标题；补丁会完整保留这些图片及其中的文字，仅汉化悬浮提示中的成就名称、达成条件和奖励。启动画面等少量装饰性图片仍可能包含原作标题；专有名词、按键名和社区梗会在确有必要时保留拉丁字母。

## 文件安全

- 补丁只替换游戏目录中的 `resources/app.asar`。
- 补丁不读取或修改游戏存档。
- 安装、检查和卸载过程均不联网。

## 许可

本仓库遵循 [MIT License](LICENSE)。译文整理相关的第三方许可与致谢见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

## 分发

可以将完整 ZIP 原样发给朋友。请保留 `LICENSE`、`THIRD_PARTY_NOTICES.md` 和 `payload\fonts\OFL.txt`，并且不要单独售卖内含字体。
