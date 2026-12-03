# bookofanswers.koplugin · 答案之书 & 读书摘抄 & 摇滚歌词

一款面向 Kindle / 墨水屏设备 KOReader 的文艺向抽卡插件。**既支持经典《答案之书》随机翻页解惑，也支持个人读书摘抄（`.sdr` 书库划线）、摇滚民谣歌词与自定义语录随机回顾**。在阅读间隙或心中有困惑时，通过手势或顶部菜单翻开一页，享受高留白的墨水屏阅读仪式感。

**v1.1.1** · [下载 Kindle 安装包](https://github.com/iamzhangjinpeng/bookofanswers.koplugin/releases/download/v1.1.1/bookofanswers.koplugin-v1.1.1-install.zip) · [Release 说明](https://github.com/iamzhangjinpeng/bookofanswers.koplugin/releases/tag/v1.1.1)

## 效果预览

以下按 Kindle Paperwhite（1072 × 1448 竖屏）比例预览，支持在阅读页或文件浏览器之上以模态浮层弹出，不干扰原阅读进度：

| 白底日期卡 · 答案之书 | 纯色深灰卡 · 答案之书 | 读书摘抄 / 划线卡片 |
| :---: | :---: | :---: |
| ![白底日期卡·答案之书](docs/calendar-answer-demo.png) | ![纯色深灰卡·答案之书](docs/dark-answer-demo.png) | ![读书摘抄与划线卡片](docs/highlight-excerpt-demo.png) |

## 核心特性

* **既能当《答案之书》，也能当随身读书摘抄盒**：
  * **经典《答案之书》词库**（`data/default_answers.lua`）：内置 **365 条**中英双语短句（一年每天不重样），覆盖果断肯定、止损拒绝、时机节奏、立刻行动、务实权衡、人际边界、自我觉察、反转视角、专注取舍、日常重启等多元场景，经全量相似度查重去水。
  * **个人读书摘抄 / 划线回顾**：自动扫描当前打开书籍内存标注及书库 `.sdr/metadata.*.lua`（同时兼容新版 `annotations` 与旧版 `highlight`，过滤 4~140 字并去重，损坏文件 `pcall` 安全容错，自动提取书名作为出处；无划线时优雅回退至经典词库）。
  * **自定义语录扩展**（`data/custom_quotes.txt`）：纯文本按行扩展，支持单行、`中文 | 英文` 及 `中文 | 英文 | 出处` 格式，文件缺失时自动生成带注释模板。
  * **摇滚与民谣歌词**：内置涵盖 54 组华语摇滚/民谣乐队与歌手的代表单句歌词（标注 `歌手 ·《歌名》`），同时支持在本地新建 `data/rock_lyrics.txt`（每行 `歌词 | 歌手 ·《歌名》`）自由扩充，在线更新不会覆盖本地文件。
  * **四种抽卡模式随心切**：支持「混合模式（答案 + 自定义 + 摘抄）」「仅经典答案」「仅我的读书划线」「摇滚歌词」。
* **双卡片主题**（参考 [yiyan.koplugin](https://github.com/iamzhangjinpeng/yiyan.koplugin) 设计，原生 `Blitbuffer` 几何绘制，无需额外 PNG 素材）：
  * **白底日期卡（默认）**：圆角大卡、英文缩写月份与日期星期、左对齐高留白排版、底部同心圆盘徽章与翻页三角。
  * **纯色深灰卡**：墨水屏深灰底色（`COLOR_GRAY_4`）与反白/浅灰层级、上方大片留白、中文标点诗意断行、底部圆角方框徽章。
* **无放回洗牌抽卡（Shuffle Deck）**：Fisher-Yates 均匀随机洗牌，一轮内不重复、跨轮防连续撞车，并将剩余牌堆持久化至 `G_reader_settings`。
* **墨水屏翻页仪式感 & 无干扰浮层**：
  * 支持全刷翻页（`UIManager:setDirty(self, "full")`，可在菜单开关）；
  * 轻触卡片内部直接翻下一张，点击空白处或按实体返回/翻页键合上卡片，模态隔离不穿透误触底层界面。
* **手动在线更新**（参考 [yiyan.koplugin](https://github.com/iamzhangjinpeng/yiyan.koplugin) 设计）：
  * 仅在菜单手动触发，不会后台静默联网。
  * 后台子进程执行请求，不阻塞阅读器 UI；直连 GitHub Release Asset API 并强制 TLS 证书与主机名校验、跳转白名单限制、文件大小与 SHA-256 校验。
  * 白名单解压并预检版本与 Lua 语法；安装前逐文件备份并校验，异常时自动逆序回滚；**始终保留用户自定义的 `data/custom_quotes.txt` 与本地 `data/rock_lyrics.txt` 不会被覆盖**。

## 目录结构

```text
bookofanswers.koplugin/
├── _meta.lua               # 插件元数据与版本号
├── main.lua                # 插件入口、菜单集成、Dispatcher 手势动作与在线更新调度
├── answer_card_widget.lua  # 白底日期卡 / 纯色深灰卡墨水屏 UI 组件
├── quote_manager.lua       # 词库加载、.sdr 划线扫描与洗牌抽卡引擎
├── updater.lua             # GitHub Release 在线更新、校验、备份与回滚模块
├── data/
│   ├── default_answers.lua # 内置 365 条中英双语《答案之书》词库与 86 条摇滚/民谣歌词
│   └── custom_quotes.txt   # 用户自定义纯文本扩展词库（在线更新不会覆盖）
└── docs/                   # README 效果预览图（不打入 Kindle 安装包）
```

## 安装与使用

1. 完全退出 KOReader，下载最新 Release 中的 `bookofanswers.koplugin-vX.Y.Z-install.zip` 并解压，将整个 `bookofanswers.koplugin` 目录复制到设备的：
   ```text
   /mnt/us/koreader/plugins/bookofanswers.koplugin/
   ```
2. 重启 KOReader。
3. **顶部菜单入口**：打开 **工具 → 答案之书**，可进行：
   * `翻开一页（随机抽卡）`
   * `卡片样式`：`白底日期卡（默认）` / `纯色深灰卡`
   * `抽卡来源模式`：`混合模式` / `仅经典答案` / `仅我的读书划线` / `摇滚歌词`
   * `重新扫描书库划线`
   * `开启翻页全刷仪式感`
   * `检查在线更新（vX.Y.Z）`：手动检查 GitHub 最新正式版并确认更新，完成后可一键重启 KOReader。
4. **手势快捷触发**：前往 **设置 → 触控手势 → 手势管理**，将任意手势绑定至通用动作 **翻开《答案之书》**（在阅读界面和文件浏览器均可触发）。

## 发布新版本（维护者）

1. 同步更新 `_meta.lua` 中的 `version` 与 `updater.lua` 中的 `VERSION`（两者必须一致，如 `1.0.1`）。
2. 提交并推送对应 tag（如 `git tag v1.0.1 && git push origin v1.0.1`）。
3. GitHub Actions（`.github/workflows/release.yml`）会自动校验版本号、打包 `bookofanswers.koplugin-v1.0.1-install.zip` 并发布正式 Release（GitHub 自动生成资产 SHA-256 摘要供在线更新校验）。
