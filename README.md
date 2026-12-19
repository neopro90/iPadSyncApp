# iPadSync — Đồng bộ 2 chiều SMB & Google Drive về bộ nhớ iPad

Ứng dụng iOS / iPadOS Native (**SwiftUI**, hỗ trợ từ **iPadOS 15.0+**) giúp đồng bộ **2 chiều (Two-Way Sync)** hoặc **1 chiều** trực tiếp giữa:
- **Máy chủ SMB2/SMB3** trong mạng Wi-Fi nội bộ (Windows PC như ổ `P:\`, NAS Synology, OpenWrt/Samba Router R3P...)
- **Google Drive** (kết nối trực tiếp qua OAuth 2.0 PKCE + REST API v3, tải/đẩy file dạng stream không tốn RAM)
- **Bộ nhớ cục bộ trên iPad** (`Tệp (Files) -> Trên iPad của tôi -> iPadSync`), kèm **bộ bảo vệ dung lượng trống an toàn** (mặc định giữ trống tối thiểu `1.5 GB` để chống tràn bộ nhớ trên iPad 32 GB) và bộ lọc tự động bỏ qua file rác (`desktop.ini`, `Thumbs.db`, `.DS_Store`).

---

## Bước 1: Build ra file `iPadSync.ipa` miễn phí qua GitHub Actions (Không cần máy Mac)

1. Đăng nhập GitHub trên trình duyệt và bấm **New repository** (ví dụ đặt tên `iPadSyncApp`, để Public hoặc Private đều được, **không** tích *Add a README*).
2. Mở **PowerShell** trên Windows và chạy lệnh đẩy code có sẵn:
   ```powershell
   cd D:\iPadSyncApp
   .\push-to-github.ps1 -RepoUrl "https://github.com/<TEN_GITHUB_CUA_BAN>/iPadSyncApp.git"
   ```
3. Mở tab **Actions** trên trang GitHub repo của bạn → workflow **Build iPadSync IPA** sẽ tự động chạy trên máy chủ macOS của GitHub (~3–4 phút).
4. Khi báo dấu tích xanh, bấm vào bản chạy đó → kéo xuống mục **Artifacts** → tải **`iPadSync-IPA`** về máy Windows và giải nén ra được file **`iPadSync.ipa`**.

---

## Bước 2: Cài trực tiếp `iPadSync.ipa` lên iPad từ Windows qua cáp USB

Máy tính của bạn đã cài sẵn **iTunes** & **Apple Mobile Device Support**, nên bạn chỉ cần công cụ **Sideloadly**:

1. Tải bản chính thức **Sideloadly (64-bit)** tại `https://sideloadly.io/` và mở lên.
2. Cắm cáp USB kết nối iPad với máy tính (mở khoá màn hình iPad và bấm **Tin cậy / Trust** nếu được hỏi).
3. Trong Sideloadly:
   - Kéo thả file **`iPadSync.ipa`** vào ô **IPA** bên trái.
   - Nhập **Apple ID** của bạn (dùng Apple ID miễn phí bình thường).
   - Bấm **Start** (lần đầu nhập mật khẩu + mã 6 số xác thực 2 lớp của Apple) → chờ 30 giây ứng dụng **iPadSync** sẽ xuất hiện ngay trên màn hình chính iPad!
4. **Cấp quyền mở ứng dụng trên iPad (chỉ làm 1 lần đầu)**:
   - Vào **Cài đặt → Cài đặt chung → Quản lý VPN & Thiết bị** → chọn email Apple ID của bạn → bấm **Tin cậy (Trust)**.
   - *(Nếu iPad chạy iPadOS 16 trở lên)*: Vào **Cài đặt → Quyền riêng tư & Bảo mật → Chế độ nhà phát triển (Developer Mode)** ở dưới cùng → Bật lên và khởi động lại iPad.

> *Lưu ý của Apple với tài khoản miễn phí*: Ứng dụng sideload bằng Apple ID miễn phí có hạn chữ ký 7 ngày; Sideloadly có chế độ **Wi-Fi Auto Refresh** tự gia hạn ngầm mỗi khi iPad và PC cùng bật, dữ liệu đã đồng bộ vẫn giữ nguyên.

---

## Bước 3: Sử dụng đồng bộ 2 chiều SMB & Google Drive trên iPad

### A. Kết nối thư mục SMB (Windows / NAS / Router)
1. Trên Windows, chuột phải vào thư mục hoặc ổ đĩa bạn muốn đồng bộ (ví dụ thư mục trong `P:\`) → **Properties → Sharing → Advanced Sharing → Share this folder** (cấp quyền **Read/Write** nếu muốn đồng bộ 2 chiều).
2. Xem địa chỉ IP nội bộ của PC bằng lệnh `ipconfig` (ví dụ `192.168.1.100`).
3. Mở **iPadSync** trên iPad → bấm **+** → chọn **SMB**:
   - Nhập IP (ví dụ `192.168.1.100`), tài khoản & mật khẩu Windows.
   - Bấm **Quét Share** để chọn tên Share, rồi bấm **Duyệt chọn thư mục trực tiếp trên SMB...**
   - Chọn **Đồng bộ 2 chiều** → **Lưu** → bấm **Sync**!

### B. Kết nối thư mục Google Drive
1. Mở trình duyệt vào `https://console.cloud.google.com/`:
   - Tạo 1 Project miễn phí → vào **APIs & Services → Library** → tìm **Google Drive API** và bấm **Enable**.
   - Vào **OAuth consent screen** → chọn *External*, điền tên app `iPadSync` và thêm chính Gmail của bạn vào mục **Test users**.
   - Vào **Credentials → Create Credentials → OAuth client ID** → chọn Application type là **`iOS`**, phần Bundle ID điền `com.r3p.ipadsync` → bấm **Create** và copy chuỗi **Client ID** (`...apps.googleusercontent.com`).
2. Mở **iPadSync** trên iPad → sang tab **Cài đặt** → dán **Client ID** vào ô Google Drive và bấm **Đăng nhập với Google**.
3. Quay lại tab **Đồng bộ** → bấm **+** → chọn **Google Drive** → bấm **Duyệt chọn thư mục trên Google Drive...** → chọn thư mục bất kỳ và bấm **Sync**!

### C. Truy cập tệp trên iPad
- Xem trực tiếp ảnh, video, PDF, Office, văn bản ngay trong tab **Tệp trên iPad** của ứng dụng, **HOẶC**
- Mở ứng dụng **Tệp (Files)** mặc định của iPad → **Trên iPad của tôi → iPadSync**! Mọi tệp bạn chỉnh sửa, thêm mới hoặc xoá trong thư mục này sẽ được tự động đồng bộ 2 chiều với SMB & Google Drive.
