# Garena Card Checker Mobile v2.4 (Android `.apk` & iOS `.ipa`)

Phiên bản di động viết bằng **Flutter** đồng bộ 100% tính năng và định dạng file với bản PC v2.4:
- **Đăng nhập Garena trực tiếp trong App** (`WebView` độc lập → tự trích xuất Cookie `HttpOnly` → tự tạo & nạp lệnh `cURL (cmd)`).
- **Quản lý nhiều tài khoản & tự động chuyển TK** ngay khi chạm hạn mức `100 lượt/ngày` hoặc hết phiên mà không bỏ sót thẻ đang tra.
- **Dùng chung file `garena_accounts.json` với PC**: Nhập trực tiếp file `garena_accounts.json` từ máy tính sang điện thoại (hoặc chia sẻ ngược lại) để không phải đăng nhập lại.
- **Đầy đủ công cụ xử lý mã thẻ**: Nút **`⚠ Copy mã bị sai`** (thiếu số, thừa số, lỗi Excel `E+15`), `Copy CHƯA dùng` (tự thêm số `0` đầu), `Chỉ kiểm tra định dạng mã thẻ (0 lượt)`, xuất & chia sẻ file `.csv` / `.txt`.

---

## 1. Cài đặt trên Android (`.apk`)
1. Chép file **`GarenaCardChecker_v2.4.apk`** sang điện thoại Android (qua Zalo, Google Drive, Telegram hoặc cáp USB).
2. Mở file `.apk` trên điện thoại → cấp quyền *Cho phép cài đặt ứng dụng không rõ nguồn gốc* (nếu được hỏi) → bấm **Cài đặt**.
3. *(Tuỳ chọn)* Nếu trên PC đã đăng nhập sẵn 5–10 tài khoản, gửi file `garena_accounts.json` từ PC sang điện thoại → mở tab **Tài khoản** → bấm **`Nhập file JSON (từ PC)`** là có ngay toàn bộ tài khoản!

---

## 2. Đóng gói & Cài đặt trên iPhone / iPad (`.ipa`)

> **Lưu ý kỹ thuật của Apple:** Trình biên dịch tạo mã máy iOS (`Xcode` + `iOS SDK`) chỉ chạy trên hệ điều hành **macOS** (máy chủ Linux/Windows không được Apple cấp phép biên dịch trực tiếp file `.ipa`). Toàn bộ mã nguồn iOS gốc (`ios/Runner/AppDelegate.swift`, `Info.plist`) và kịch bản đóng gói tự động đã được cấu hình sẵn 100%.

### Cách tạo file `GarenaCardChecker_v2.4.ipa` miễn phí không cần máy Mac (GitHub Actions)
1. Tạo một repository mới trên GitHub (có thể để **Private**).
2. Tải toàn bộ nội dung thư mục `mobile_app/` lên repository đó (đảm bảo giữ nguyên thư mục `.github/workflows/build_ipa_apk.yml`).
3. Vào tab **Actions** trên GitHub → workflow **`Build iOS IPA & Android APK`** sẽ tự chạy trên máy chủ `macos-latest` của GitHub (khoảng 3–4 phút).
4. Khi chạy xong, kéo xuống mục **Artifacts** ở cuối trang để tải **`GarenaCardChecker-iOS-IPA`** (bên trong là file **`GarenaCardChecker_v2.4.ipa`**).

*(Nếu bạn có máy Mac cài sẵn Flutter & Xcode, chỉ cần chạy `./build_ipa_macos.sh` là ra ngay `GarenaCardChecker_v2.4.ipa`).*

### Cách cài file `.ipa` vào iPhone (từ máy tính Windows hoặc Mac)
Vì file `.ipa` cài ngoài App Store cần ký chứng chỉ Apple ID của chính bạn:
1. Tải công cụ miễn phí **Sideloadly** (https://sideloadly.io/) hoặc **AltStore** trên máy tính Windows/Mac.
2. Cắm cáp iPhone vào máy tính, mở **Sideloadly**.
3. Kéo file **`GarenaCardChecker_v2.4.ipa`** vào Sideloadly, nhập Apple ID của bạn và bấm **Start**.
4. Trên iPhone: vào **Cài đặt → Cài đặt chung → Quản lý VPN & Thiết bị** → chọn tin cậy (Trust) Apple ID của bạn (và bật *Chế độ nhà phát triển / Developer Mode* nếu dùng iOS 16+).
