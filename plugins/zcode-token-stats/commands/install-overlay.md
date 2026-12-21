---
description: 安装或更新 ZCode Token 统计胶囊（direct SQLite 架构）
---

帮用户安装或更新 ZCode Token 统计胶囊。该流程会修改 ZCode 的 `app.asar`（只追加一行 loader 引用），必须完全退出 ZCode 后重新打开才生效；不创建后台任务、常驻进程或登录启动项。

按以下步骤执行：

1. 先运行版本检查，把结果解读给用户：

   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/scripts/update-overlay.ps1" -Check
   ```

2. 如果已安装且已是最新版本：告知无需操作，结束。
3. 如果未安装或有更新，说明安装无法在 ZCode 运行期间完成：ZCode 退出时会结束它启动的全部进程，所以从会话里发起的安装或“等待 ZCode 退出后再装”的进程都不会生效。请用户二选一：
   - 保存工作并完全退出 ZCode，然后在 ZCode 之外运行安装包里的 `安装.cmd`；或在普通的 PowerShell 窗口里运行：

     ```powershell
     powershell.exe -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/scripts/update-overlay.ps1" -Install
     ```

   - 以后通过安装包里的 `启动 ZCode.cmd` 打开 ZCode：它在 ZCode 未运行时先检查并补装统计胶囊，再启动 ZCode。
4. 用户重新打开 ZCode 后，再运行一次第 1 步确认已安装。胶囊出现在输入框工具栏，展开面板在胶囊上方。
5. 从 https://github.com/Freegg-top/zcode-token-stats/releases 可手动下载安装包；下载或校验失败时，检查网络后最多重试一次。
6. 不要在用户未确认的情况下关闭或重启 ZCode，也不要从会话里派生等待 ZCode 退出的进程。
