# bookofanswers.koplugin · 答案之书

一款面向 Kindle / 墨水屏设备 KOReader 的文艺向抽卡插件。在阅读间隙或心中有困惑时，通过手势或顶部菜单翻开一页，在《答案之书》中英双语短句、自定义语录与个人读书划线（`.sdr` 高亮）中抽取一条答案卡片。

## 核心特性

* **双卡片主题**（参考 [yiyan.koplugin](https://github.com/iamzhangjinpeng/yiyan.koplugin) 设计，原生 `Blitbuffer` 几何绘制，无需额外 PNG 素材）：
  * **白底日期卡（默认）**：圆角大卡、英文缩写月份与日期星期、左对齐高留白排版、底部同心圆盘徽章与翻页三角。
  * **纯色深灰卡**：墨水屏深灰底色（`COLOR_GRAY_4`）与反白/浅灰层级、上方大片留白、中文标点诗意断行、底部圆角方框徽章。
* **三类词库来源**：
  * **内置经典库**（`data/default_answers.lua`）：内置 64 条涵盖肯定、否定、等待、转折、内省的中英双语短句。
  * **个人读书划线**：自动扫描当前打开书籍内存标注及书库 `.sdr/metadata.*.lua`（兼容新版 `annotations` 与旧版 `highlight`，过滤 4~140 字并去重，损坏文件 `pcall` 安全容错，无划线时自动优雅降级回退至经典词库）。
  * **自定义语录**（`data/custom_quotes.txt`）：纯文本按行扩展，支持单行、`中文 | 英文` 及 `中文 | 英文 | 出处` 格式，文件缺失时自动生成带注释模板。
* **无放回洗牌抽卡（Shuffle Deck）**：Fisher-Yates 均匀随机洗牌，一轮内不重复、跨轮防连续撞车，并将剩余牌堆持久化至 `G_reader_settings`。
* **墨水屏翻页仪式感**：支持全刷翻页（`UIManager:setDirty(self, "full")`，可在菜单开关）；轻触卡片内部直接翻下一张，点击空白处或按实体返回/翻页键合上卡片。

## 目录结构

```text
bookofanswers.koplugin/
├── _meta.lua               # 插件元数据
├── main.lua                # 插件入口、菜单集成与 Dispatcher 手势动作注册
├── answer_card_widget.lua  # 白底日期卡 / 纯色深灰卡墨水屏 UI 组件
├── quote_manager.lua       # 词库加载、.sdr 划线扫描与洗牌抽卡引擎
└── data/
    ├── default_answers.lua # 内置 64 条中英双语《答案之书》基础词库
    └── custom_quotes.txt   # 用户自定义纯文本扩展词库
```

## 安装与使用

1. 完全退出 KOReader，将整个 `bookofanswers.koplugin` 目录复制到设备的：
   ```text
   /mnt/us/koreader/plugins/bookofanswers.koplugin/
   ```
2. 重启 KOReader。
3. **顶部菜单入口**：打开 **工具 → 答案之书**，可进行：
   * `翻开一页（抽取答案）`
   * `卡片样式`：`白底日期卡（默认）` / `纯色深灰卡`
   * `抽卡来源模式`：`混合模式` / `仅经典答案` / `仅我的读书划线`
   * `重新扫描书库划线`
   * `开启翻页全刷仪式感`
4. **手势快捷触发**：前往 **设置 → 手势管理**，将任意手势绑定至全局动作 **翻开《答案之书》**（在阅读界面和文件浏览器均可触发）。
