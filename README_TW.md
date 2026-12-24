<div align="center">
  <img src="Resources/AppIcon.svg" alt="" width="160">
  <h1>Magic</h1>
  <p><b>Mac 上的 Git 工具。原生、快速，一個視窗就夠。</b></p>
  <p><a href="README.md">English</a> · 繁體中文</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-14%2B-black?style=flat-square" alt="macOS 14 以上">
    <img src="https://img.shields.io/badge/Swift-5-orange?style=flat-square" alt="Swift 5">
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL_v3-blue?style=flat-square" alt="GPL v3"></a>
  </p>
</div>

<p align="center">
  <img src="docs/images/zh/history.png" alt="Magic 的提交歷史" width="1000">
</p>

**Mac + Git = Magic。** 看清楚分支的來龍去脈，只暫存你要的那幾行，然後提交，不必在一堆視窗之間切換。Magic 直接使用你現有的 `git`，原本的設定、hook 和登入憑證都能沿用。

## 功能

- **所有專案一覽**：每個專案的分支、變更與未推送的提交都在清單上，可以篩選和釘選
- **一眼看懂歷史**：所有分支的彩色圖，可用主旨、作者或 SHA 搜尋
- **大型 repo 也快**：即使載入 10 萬筆提交，約 0.1 秒就看到第一批
- **精準提交**：暫存整個檔案、一個區塊或單獨一行，旁邊就是提交訊息
- **檔案歷史與 Blame**：跨改名追蹤檔案，並查看每次變更之前的樣子
- **互動式 Rebase**：拖曳調整順序，合併、改訊息或刪除提交
- **日常 Git 操作**：分支、合併、Cherry-pick、Revert、重設、Stash、忽略檔案、管理遠端與標籤、擷取、拉取，推送時可選擇遠端與分支
- **復原**：找回捨棄的變更，也能退回提交、重設、合併、Rebase、拉取或刪除分支之前的狀態
- **清楚的差異**：標出行內改動、並排顯示、忽略空白，圖片也能前後對照
- **子模組與 worktree**：狀態就在側邊欄，和分支放在一起
- **加入自己的工具**：用外掛把腳本放進工具列和選單

## 安裝

需要 macOS 14 以上與 Command Line Tools（`xcode-select --install`）。安裝時會在你的 Mac 上編譯，約需一分鐘。

```bash
curl -fsSL https://raw.githubusercontent.com/alandevc8763/Magic/main/install.sh | bash -s -- --lang zh-Hant
```

Magic 會自動更新：每隔幾小時向 GitHub 查詢新版本，在背景下載，按下**更新**或結束 App 時安裝。可以在**設定 > 一般**關閉。要解除安裝，把 `Magic.app` 移到垃圾桶即可。

<details>
<summary><b>選項</b></summary>

| 選項 | 說明 |
| --- | --- |
| `--lang en` | 英文，沒有指定時的預設值 |
| `--lang zh-Hant` | 繁體中文 |
| `--lang system` | 跟隨 macOS 的語言 |
| `--prefix 資料夾` | App 的安裝位置，預設是 `/Applications` |

之後可以在**設定 > 一般**更改語言。

</details>

## 使用方式

### 只提交你要的內容

<img src="docs/images/zh/changes.png" alt="暫存一個區塊" width="1000">

按下**暫存此區塊**，或在差異中選取幾行，只暫存那幾行。在其他地方做的修改會自動顯示。

### 查出一行程式碼的由來

<img src="docs/images/zh/blame.png" alt="檔案的 Blame" width="1000">

按 ⇧⌘O 並輸入路徑的一部分。在 Blame 中可以一直往前，看每次變更之前的版本。

### 快捷鍵

| 按鍵 | 動作 |
| --- | --- |
| ⌘0 | 顯示所有專案 |
| ⌘1、⌘2 | 變更、歷史 |
| ⌘↩ | 提交 |
| ⇧⌘F、⇧⌘L、⇧⌘P | 擷取、拉取、推送 |
| ⌘. | 取消擷取、拉取或推送 |
| ⌥⌘Z | 復原捨棄、提交、重設、合併或 Rebase |
| ⇧⌘B | 建立分支 |
| ⇧⌘O | 尋找檔案 |
| ⌃⌘T | 在終端機開啟資料夾，可在「設定 > 一般」選擇 App |
| ⇧⌘N | Clone |
| ⌘R | 重新整理 |

## 跟上遠端的變動

Magic 每 15 分鐘會為開啟中的 repo 擷取一次遠端，有新提交或新分支時在視窗上方提示，但不會自動合併。遠端已刪除的分支會從側邊欄消失，你的本機分支會保留。可以在**設定 > 一般**調整間隔或關閉。

遠端需要密碼，或 SSH 第一次連線到某個伺服器時，Magic 會開啟視窗詢問。Magic 本身不儲存密碼：除非你另外設定過，git 會把密碼存進 macOS 鑰匙圈。背景擷取失敗時，視窗上方會顯示提示。伺服器停止回應約一分鐘後會自動放棄。

## 預設就安全

- 捨棄變更、刪除分支或 Stash、中止合併之前，都會先確認
- 捨棄、提交、重設、合併、Rebase、拉取，以及刪除分支、標籤或 Stash 之前，Magic 會先備份目前的狀態。用**復原**（⌥⌘Z）就能找回，復原本身也能再復原，而且不會動到遠端
- 最近 50 份備份會在 repo 裡的 `refs/magic/undo` 保留 30 天。所以捨棄的密碼仍會留在 `.git`。在復原視窗選擇**清除清單…**會移除這些備份，內容則要等 git 下次清理時才會真正刪除，通常是兩週後。`git log --all` 也會列出清單中的備份。推送分支或標籤不會包含它們，`git push --mirror` 則會
- 捨棄未追蹤的檔案時，也會移到垃圾桶；超過 100 MB 的檔案只會在垃圾桶
- 強制推送前會列出將被取代的提交；如果之後有人推送了其他內容，就會被拒絕
- 重設分支，以及捨棄檔案、區塊或幾行之前，會先告訴你會失去什麼
- 外掛在你啟用之前不會執行

## 外掛

外掛就是一個腳本加上簡短的描述檔。**設定 > 外掛**可以建立範本，格式說明在 [docs/plugins.md](docs/plugins.md)（英文）。

## 參與開發

專案架構、建置與測試方式請見 [CONTRIBUTING.md](CONTRIBUTING.md)（英文）。

## 授權

[GPL-3.0](LICENSE)
