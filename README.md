# Cyberduck Swift

以 Swift 重新撰寫的 Cyberduck macOS 原生版本（第一階段）。和 Java 版並存、互不影響。

## 功能

- **協定**：SFTP（密碼或 OpenSSH 格式的 Ed25519／RSA 私密金鑰）、FTP、FTPS（明確 TLS／隱含 TLS）、Google Drive、Dropbox、OneDrive
- **帳號管理、快速登入**：在側邊欄存放帳號，按兩下即可連線；「檔案 › 快速連線」可用 ⌥⌘1…9。密碼與 OAuth 權杖存在「鑰匙圈」
- **分頁多開連線**：每個視窗分頁是一條獨立連線（macOS 原生視窗分頁），可用 ⌘T、分頁列的「+」或「合併所有視窗」
- **檔案操作**：瀏覽、篩選、下載／上傳（含資料夾、拖放上傳）、新增資料夾、重新命名、刪除；雲端服務的刪除會移到垃圾桶
- **傳輸與紀錄頁**：傳輸進度可取消；紀錄頁顯示通訊內容（不記錄密碼）
- 結束 App 時**沒有贊助視窗**；只有在傳輸仍在進行時才會詢問

UI 依照專案 `macos-ui-design` skill：頁面切換使用 `NSToolbarItemGroup`（macOS 27 上 `role = .tabs`）、原生工具列搜尋欄、Liquid Glass 圓形圖示按鈕與膠囊按鈕、未儲存變更的「取消／不儲存／儲存」確認。

## 建置與執行

需要 Xcode 26 以上（macOS 26 SDK 才有 Liquid Glass API）。

```bash
cd CyberduckSwift
scripts/build-app.sh          # 產生 build/Cyberduck Swift.app（release，ad-hoc 簽章）
open "build/Cyberduck Swift.app"
```

測試：

```bash
swift test                                         # 單元測試
DUCK_LIVE=1 swift test --filter LiveServerTests    # 連到公開唯讀測試伺服器 test.rebex.net
```

## 雲端服務設定

Google Drive、Dropbox、OneDrive 需要你自己註冊的 OAuth 應用程式用戶端 ID，在「設定 › 雲端服務」填寫：

| 服務 | 註冊方式 | 重新導向 URI |
| --- | --- | --- |
| Google Drive | Google Cloud Console 建立「電腦版應用程式」OAuth 用戶端並啟用 Drive API；需要用戶端密鑰 | 自動（loopback） |
| Dropbox | App Console 建立 Scoped access App，開啟 `files.content.read/write`、`account_info.read` | 需加入 `http://localhost:8239/oauth2callback` |
| OneDrive | Microsoft Entra 註冊應用程式，平台選「行動與桌面應用程式」 | 加入 `http://localhost` |

登入流程是 OAuth 2.0 授權碼 + PKCE，透過系統瀏覽器與本機 loopback（RFC 8252），權杖存在鑰匙圈並自動更新。

## 架構

- `Sources/DuckCore`：與 UI 無關的核心。`RemoteFileSystem` 協定對應 Java 版的 `ListService`／`Read`／`Write`／`Directory`／`Delete`／`Move` 等 feature；各協定各自一個實作。
- `Sources/CyberduckApp`：AppKit 視窗與工具列 + SwiftUI 內容。每個 `BrowserWindowController` 擁有一個 `BrowserModel`（一條連線）。

## 已知限制

- 這是第一階段的子集：尚未支援 S3、WebDAV 等其他協定，也沒有 Cryptomator、同步、編輯後自動上傳、續傳、權限修改。
- FTP 只支援被動模式；FTPS 為了讓資料通道重用控制通道的 TLS session，使用已棄用的 Secure Transport（`SSLSetPeerID`），因此 FTPS 最高為 TLS 1.2。
- SFTP 使用 [Citadel](https://github.com/orlandos-nl/Citadel)；它依賴第三方的 `swift-nio-ssh` fork，升級前請審視。
- 主機金鑰採「首次信任」並存在 `~/Library/Application Support/Cyberduck Swift/known_hosts.json`，不讀取 `~/.ssh/known_hosts`。
- ad-hoc 簽章的 App 每次重新建置後，鑰匙圈可能會再詢問一次存取權限。
