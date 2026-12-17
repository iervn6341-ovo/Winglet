# Winglet

Winglet：以 Swift 重新撰寫、源自 [Cyberduck](https://github.com/iterate-ch/cyberduck) 的 macOS 原生檔案傳輸 App（第一階段）。依 Cyberduck 的授權以 GPL-3.0 釋出（見 `LICENSE`）。

## 功能

- **協定**：SFTP（密碼或 OpenSSH 格式的 Ed25519／RSA 私密金鑰）、FTP、FTPS（明確 TLS／隱含 TLS）、Google Drive、Dropbox、OneDrive
- **帳號管理、快速登入**：在側邊欄存放帳號，按兩下即可連線；「檔案 › 快速連線」可用 ⌥⌘1…9
- **密碼（比照原版 Cyberduck）**：預設存在「鑰匙圈」；每個帳號可關閉「加入鑰匙圈」，「設定 › 一般 › 使用鑰匙圈儲存密碼」可整個停用（對應原版 `connection.login.keychain`）。沒有儲存密碼或登入失敗時，連線會跳出登入視窗，附「加入鑰匙圈」勾選框；不加入的密碼只保留到結束 App。雲端硬碟的 OAuth 權杖一律存在鑰匙圈
- **分頁多開連線**：每個視窗分頁是一條獨立連線（macOS 原生視窗分頁），可用 ⌘T、分頁列的「+」或「合併所有視窗」
- **顯示隱藏檔案**：「顯示方式 › 顯示隱藏檔案」或 ⌘⇧.（和 Finder 相同），也可在「設定 › 一般」切換；FTP 會先用 `LIST -a` 取得點開頭的檔案，伺服器不接受時改用 `LIST`
- **SFTP 私密金鑰**：路徑可留空，預設依序使用 `~/.ssh/id_ed25519`、`~/.ssh/id_rsa`
- **檔案操作**：瀏覽、篩選、下載／上傳（含資料夾）、新增資料夾、刪除；雲端服務的刪除會移到垃圾桶
- **連結**：符號連結顯示為 `l` 權限並加上替身箭頭；指向資料夾的連結可像資料夾一樣開啟。SFTP 會同時查詢所有連結的目標，資料夾內容也會暫存，回到看過的資料夾時立即顯示再於背景更新
- **重新命名（和 Finder 相同）**：按 Return，或在已選取的名稱上慢慢再按一下，直接在清單裡改名（不含副檔名的部分會先選取，Esc 取消）；開啟改用按兩下、⌘↓ 或 ⌘O。雲端硬碟也適用
- **快速查看**：空白鍵或 ⌘Y；檔案會先下載到暫存資料夾（同一版本只下載一次），方向鍵可切換
- **拷貝路徑**：⌥⌘C 拷貝選取項目（未選取時為目前資料夾）的路徑；Google Drive／OneDrive 顯示資料夾名稱組成的路徑
- **複製／搬移**：⌘C 後到其他資料夾或分頁按 ⌘V 貼上（從 Finder 拷貝的檔案會上傳）；右鍵或「檔案」選單的「複製至…」「移動至…」可選目的資料夾；在清單內把項目拖到資料夾上即搬移（按住 ⌥ 為複製），拖到其他分頁為複製。同一條連線上的搬移是伺服器端改名，Dropbox／Google Drive（檔案）／OneDrive 的複製在伺服器端完成，其餘經由本機暫存。與既有名稱相同的複製品會命名為「名稱 拷貝」
- **拖放**：從 Finder 拖進檔案清單即上傳；把檔案或資料夾從清單拖到 Finder，放下時才直接下載到該位置（`NSFilePromiseProvider`）
- **路徑列**：SFTP／FTP 從根目錄 `/` 開始顯示完整路徑（例如 `/ › home › ubuntu`），可直接點上層資料夾；視窗標題下方也顯示完整路徑。滑過時有淡色底；路徑過長時把指標停在左右邊緣，會往該方向捲動（越靠邊越快）
- **連線清單分群**：「檔案 › 新增群組…」或右鍵建立群組；拖曳連線或群組標題即可排序，也可用右鍵的「移到群組」「上移」「下移」；群組可收合。排列存在資料夾內的 `sidebar.json`
- **傳輸與紀錄面板**：按工具列的「傳輸與紀錄」（或 ⌘1／⌘2）從右側滑出；傳輸可取消，進行中的數量會顯示在按鈕徽章上；紀錄顯示通訊內容（不記錄密碼）
- 結束 App 時**沒有贊助視窗**；只有在傳輸仍在進行時才會詢問

UI 依照專案 `macos-ui-design` skill：

| 元件 | 做法 |
| --- | --- |
| 分頁切換（設定視窗、傳輸／紀錄、SSH 驗證方式） | 原生 `NSToolbarItemGroup`／`NSSegmentedControl`，macOS 27 上 `role = .tabs`，工具列外自行補上 hover pill |
| 動作按鈕 | B3/B4：原生 Liquid Glass 材質上的自訂膠囊文字按鈕與圓形圖示按鈕，提供柔和焦點邊（不用藍色光暈）、hover 與按壓回饋 |
| 未儲存變更確認 | 原生 `.glass`／`.glassProminent` 膠囊列：取消、紅字不儲存、藍色儲存 |
| 帳號編輯、設定 | Control Center 式玻璃模組，取代 grouped `Form`；一般尺寸原生開關 |
| 下拉選單 | 共用玻璃下拉（M2/M1）：hover 比選取淡、鍵盤上下／Return／Esc |
| 輸入框 | I1 膠囊輸入面＋柔和焦點邊；工具列搜尋欄維持系統樣式 |
| 側邊欄 | D1：會移動的玻璃選取膠囊、玻璃動作列；檔案表格與紀錄維持穩定的閱讀底面 |

其他介面細節：工具列按鈕使用原生「圖示與文字」模式（名稱顯示在按鈕下方）；新增／編輯帳號的視窗依內容調整高度、不捲動，必要時主視窗會暫時變高，關閉後還原；滑鼠停在按鈕上約 0.35 秒就會顯示提示（`NSInitialToolTipDelay`，可用 `defaults write` 覆寫）。

## 下載

[GitHub Actions](../../actions/workflows/build.yml) 每次推送到 `main` 都會建置並測試，打包好的 `Winglet.zip` 在該次執行的 Artifacts；推送 `v*` 標籤（例如 `git tag v0.1.0 && git push origin v0.1.0`）會另外發布到 [Releases](../../releases)。

CI 沒有簽章憑證，App 是 ad-hoc 簽章、也沒有經過 Apple 公證，所以下載後第一次打開會被 Gatekeeper 擋下：到「系統設定 › 隱私權與安全性」按「強制打開」，或在終端機執行 `xattr -dr com.apple.quarantine Winglet.app`。CI 版只有 Apple silicon（arm64）。

## 建置與執行

需要 Xcode 27（macOS 27 SDK）才能編譯；App 最低支援 macOS 26（Liquid Glass API），`role = .tabs` 在 macOS 27 才有，macOS 26 上退回一般分段控制。

```bash
scripts/build-app.sh          # 產生 build/Winglet.app（release）
open "build/Winglet.app"
```

**圖示**：`Resources/AppIcon.icon`（Icon Composer 格式，可用 Xcode 附的 Icon Composer 開啟編輯），建置時由 `actool` 編成 `Assets.car` 與舊系統用的 `AppIcon.icns`。macOS 26 只會把 `Assets.car` 的新式圖示畫成滿版；單用 `.icns` 會被縮小放進灰色底板。

**簽章**：第一次在終端機執行 `build-app.sh` 時，會列出這台 Mac 的簽章憑證讓你選，選擇記在 `.codesign-identity`（不進 git）；要重選加 `--choose-identity`，也可用環境變數 `CODESIGN_IDENTITY`（憑證名稱、SHA-1，或 `-` 表示 ad-hoc）。沒有終端機時（例如 CI）用 ad-hoc。

建議選一張憑證；免費 Apple ID 在 Xcode › 設定 › 帳號 建立的「Apple Development」憑證就可以。用固定憑證簽章時，App 的身分在每次重新建置後都相同，鑰匙圈會直接把它自己存的密碼交給它，不會要求輸入 Mac 密碼；ad-hoc 簽章的身分是每次建置都不同的雜湊值，所以每次重新建置後鑰匙圈都會再詢問。這樣簽的 App 只能在自己的 Mac 上用，要發給別人需要 Developer ID 與公證。

測試：

```bash
swift test                                         # 單元測試
DUCK_LIVE=1 swift test --filter LiveServerTests    # 連到公開唯讀測試伺服器 test.rebex.net
```

開發時若要和平常使用的 App 分開資料（帳號清單、known_hosts），可設定 `CYBERDUCK_SWIFT_SUPPORT_DIR` 指向另一個資料夾，例如
`open -n --env CYBERDUCK_SWIFT_SUPPORT_DIR=/tmp/duck-dev "build/Winglet.app"`。密碼仍存在同一個「鑰匙圈」服務中。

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
- 改用另一張憑證（或 ad-hoc）簽章後，之前存的密碼第一次讀取時鑰匙圈會再詢問一次。
- 改名為 Winglet 後，內部識別仍沿用舊值，讓既有帳號與密碼不受影響：Bundle ID `local.cyberduck.swift`、資料夾 `~/Library/Application Support/Cyberduck Swift`、鑰匙圈服務 `CyberduckSwift`。
