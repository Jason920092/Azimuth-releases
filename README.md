# Azimuth 安裝說明

這裡是 **Azimuth — Implant Planning**（植牙規劃軟體）的安裝程式。照著下面的步驟做，就能在自己的電腦裝好 Azimuth。

這裡只有安裝程式，沒有 Azimuth 本身；安裝時要用一組 **token**（一串英文和數字組成的鑰匙）才能下載。

## 1. 安裝前準備

- **一台 Windows 10 或 11 的電腦**（64 位元）。不需要系統管理員權限。
- **你的 token：** 請向提供 Azimuth 給你的人索取。每個人有自己的一組，請不要轉給別人。
- **網路：** 第一次安裝要下載好幾百 MB 的檔案；選擇一起安裝自動分割時，0.8.0b6 要再多約 2–3 GB（硬碟請留 10 GB 以上）；下一版起 RTX 顯示卡約 1.5 GB，其他顯示卡約 300 MB。請在穩定的網路下進行。
- **顯示卡（選配）：** 自動分割要用顯示卡。0.8.0b6 只支援 NVIDIA；下一版起 AMD、Intel 也可以，NVIDIA RTX 最快。沒有也能使用 Azimuth：會自動改用閾值分出骨頭和牙齒，但沒有下顎神經管，準確度也比較低。

## 2. 安裝（Windows）

1. 下載 **[Azimuth-Setup.exe](https://github.com/Jason920092/Azimuth-releases/releases/download/setup/Azimuth-Setup.exe)**，下載好後雙擊它。
2. 畫面跳出「Windows 已保護您的電腦」時，按 **其他資訊**，再按 **仍要執行**。（這是因為安裝程式沒有向微軟購買簽章，不是病毒。）
3. 看到「貼上 Azimuth 的 token」：把你的 token 貼進框框（畫面只會顯示圓點），按 **下一步**。
4. 問你「自動分割」需要的套件要不要現在安裝：建議選 **現在一起安裝**。安裝程式會依你的顯示卡選對應的版本。
5. 按 **安裝**。這時會另外開一個黑色視窗，一行一行顯示正在做什麼。**請不要關掉它**，它會依序：
   - 下載並安裝 3D Slicer（Azimuth 用來顯示影像的軟體）
   - 下載並安裝最新版 Azimuth
   - 安裝 Azimuth 需要的套件和自動分割工具（這一步畫面上不會有新視窗，請耐心等）
   - 在桌面和開始功能表建立 **Azimuth** 捷徑
6. 黑色視窗自己關掉、安裝程式顯示完成後，勾選 **現在開啟 Azimuth**，按 **完成**。

之後從桌面的 **Azimuth** 圖示開啟即可。

## 3. 第一次開啟

- 開啟時會先看到 Azimuth 的啟動畫面，接著出現主畫面。
- 安裝時選了「稍後再裝」的話，第一次使用自動分割時會再下載分割用的模型和套件，會比較久；之後就不用再等。
- 怎麼操作，請按 Azimuth 畫面上方的 **說明**。

## 4. 更新

- 開啟 Azimuth 時，如果有新版本，會跳出更新說明：按 **現在更新**，裝好後關閉 Azimuth 再重新開啟，就是新版。按 **稍後** 也可以，之後從 **工具 → 檢查更新** 更新。
- 新版有問題時，可以從 **工具 → 換回上一版** 換回來。
- 病例和設定不會因為更新或換回而改變。

## 5. 常見問題

- **安裝中途停下來、出現紅字：** 黑色視窗裡的紅字就是原因。按 Enter 關閉後，處理好問題，再雙擊一次 Azimuth-Setup.exe 即可；已經裝好的部分會保留，不會重頭下載。
- **「GitHub 拒絕存取」：** token 打錯、過期，或已被停用。請向提供 Azimuth 給你的人要一組新的，重新執行安裝程式並貼上新的 token。
- **「連不到 GitHub」：** 請確認網路，或換一個網路再試（有些醫院或公司的網路會擋下載）。
- **「Slicer 的安裝路徑只能有英文字元」：** 你的 Windows 帳號名稱含有中文。請改用英文名稱的 Windows 帳號安裝。
- **「驅動程式太舊」：** 照畫面上的網址更新 NVIDIA 驅動程式，重新開機，再執行一次 Azimuth-Setup.exe。
- **有顯示卡，自動分割卻說不能用：** 在 Azimuth 的 **影像確認 → 牙齒、骨與神經管分割** 按 **檢查並修復顯示卡分割**。
- **工作列顯示的是 Slicer 的圖示：** 在那個圖示上按右鍵取消釘選，再執行一次 Azimuth-Setup.exe，然後從桌面的 Azimuth 開啟。
- **防毒軟體擋住：** 請允許 Azimuth-Setup.exe 執行，或暫時關閉防毒軟體再安裝。
- **token 過期後無法更新：** 拿到新的 token 後，在 Azimuth 裡按 **工具 → 更新設定（GitHub token）…** 貼上，或重新執行一次安裝程式。
- **想重新安裝：** 直接再執行一次 Azimuth-Setup.exe。

## 6. 其他安裝方式

### Windows：用命令列安裝

不想用安裝精靈時：按 `Win`＋`R`，輸入 `cmd` 後按 Enter，把下面這一行整行貼上，再按 Enter，然後照畫面指示貼上 token：

```
powershell -NoProfile -ExecutionPolicy Bypass -Command "$f = Join-Path $env:TEMP 'azimuth-install.ps1'; iwr -useb https://raw.githubusercontent.com/Jason920092/Azimuth-releases/main/install.ps1 -OutFile $f; & $f"
```

### Mac（實驗性）

打開「終端機」，貼上這一行後按 return，然後照畫面指示貼上 token：

```
curl -fsSL https://raw.githubusercontent.com/Jason920092/Azimuth-releases/main/install.sh | bash
```

裝好後，從「應用程式」裡的 **Azimuth** 開啟。Mac 目前用閾值分出骨頭和牙齒；下一版（0.8.0b6 之後）起改用處理器自動分割，會比較慢，還沒在 Mac 上實測。PDF 報表可能無法產生（HTML 報表可以）。Apple 晶片的 Mac 上，3D Slicer 5.12 是 Intel 版、透過 Rosetta 執行，macOS 可能跳出「需要更新 App」的提示，現在不影響使用。下載中斷時再執行一次同一行指令，會接著下載。第一次試裝時，請把終端機上的文字全部留下來，出問題時才好修。

## 7. 這裡的檔案

| 檔案 | 用途 |
|---|---|
| `Azimuth-Setup.exe`（在 [Releases](https://github.com/Jason920092/Azimuth-releases/releases/tag/setup)） | Windows 安裝精靈 |
| `install.ps1` | Windows 命令列安裝程式（安裝精靈裡用的也是它） |
| `install-windows.bat` | 下載整個資料夾後，雙擊它就會執行 `install.ps1` |
| `install.sh` | Mac 安裝程式（實驗性） |

這裡的檔案由 Azimuth 的開發端自動同步，請不要直接在這裡修改。
