# Màn hình PC → iPhone qua cáp USB (không cần mạng) – v2

Truyền màn hình Windows sang iPhone bằng **dây cáp**: không cần WiFi, không cần Điểm truy cập, không cần Internet.

**Có gì mới trong v2**
- **Video H.264 dùng card đồ hoạ** (NVIDIA / Intel / AMD; không có thì dùng CPU). FPS tự động bằng tần số quét của Windows (60/120/144 Hz…), tối đa bằng màn iPhone (60, hoặc 120 với iPhone ProMotion). Bản cũ dùng ảnh JPEG chỉ được khoảng 10 fps.
- **Biến iPhone thành màn hình phụ** (mở rộng màn hình Windows).
- **Trang Cài đặt trong app iPhone** (nút ⚙︎): màn hình truyền, FPS, chất lượng, độ phân giải, kiểu truyền, tỉ lệ khung hình, chiều màn hình, ẩn nút toàn màn hình, hiện FPS, phóng to, giữ màn hình sáng, điều khiển, cuộn…

| Thư mục | Chạy ở đâu | Vai trò |
|---|---|---|
| `pc/` | Windows | Chụp màn hình bằng DirectX (ffmpeg `ddagrab`), mã hoá H.264 và gửi qua cáp. |
| `ios/` | iPhone (app **"Màn hình PC"**) | Giải mã bằng phần cứng iPhone, hiển thị, và gửi cảm ứng/phím về PC. |

---

## Cập nhật từ bản cũ

1. Mở thư mục `D:\ScreenShareCable` bằng VS Code.
2. Vào **Source Control**, gõ nội dung commit (ví dụ `v2`), rồi bấm **Commit** và **Sync Changes**.
3. GitHub sẽ tự build lại. Vào tab **Actions** của repo, chờ dấu ✓, rồi tải **USBScreen-ipa** về.
4. Cài lại vào iPhone bằng Sideloadly như lần trước.
5. Chạy `pc\Chay-Truyen-Qua-Cap.bat`. Lần đầu chương trình sẽ hỏi có **tải ffmpeg** không: gõ **Y**.
   - Dung lượng khoảng 130 MB, tải 1 lần, lưu vào `pc\ffmpeg`.
   - Nguồn tải: github.com/BtbN/FFmpeg-Builds.

> Nếu build bị ✗ đỏ, bấm vào bước bị đỏ, copy log lỗi và gửi cho Claude để sửa.

## Lần đầu cài (nếu chưa làm)

1. **Đóng gói app iPhone (không cần Mac):**
   - Mở thư mục bằng VS Code.
   - Chuyển `build-ipa.yml` vào thư mục `.github/workflows`.
   - Bấm **Publish to GitHub**. GitHub tự build, xong thì vào **Actions > Artifacts** tải **USBScreen-ipa**.
2. **Cài app:** dùng Sideloadly với Apple ID của bạn (https://sideloadly.io; cần iTunes và iCloud bản tải từ web Apple).
3. **Cho phép app chạy trên iPhone:**
   - Vào **Cài đặt > Cài đặt chung > Quản lý VPN & thiết bị**, chọn Apple ID của bạn, bấm **Tin cậy**.
   - Với iOS 16 trở lên: vào **Quyền riêng tư & Bảo mật > Chế độ nhà phát triển**, bật lên.
   - Apple ID miễn phí chỉ cho app chạy 7 ngày; hết hạn thì cài lại bằng Sideloadly.

## Sử dụng

1. Cắm cáp và mở app **Màn hình PC** trên iPhone.
2. Chạy `pc\Chay-Truyen-Qua-Cap.bat`. Khi thấy dòng xanh `ĐANG TRUYỀN video H.264 (h264_nvenc) 1920x1080 @60fps…` là đã chạy.
3. Bấm **⚙︎ Cài đặt** trong app để chỉnh mọi thứ. Các thay đổi áp dụng ngay, PC tự khởi động lại luồng video trong khoảng 1 giây.

**Thao tác trên iPhone**

| Thao tác | Tác dụng |
|---|---|
| Chụm 2 ngón | Phóng to (chế độ xem) |
| Chạm 1 lần | Ẩn/hiện thanh nút (chế độ xem) |
| Chạm 3 ngón | Ẩn/hiện thanh nút (mọi chế độ) |
| Nút **Điều khiển** | Bật/tắt điều khiển PC bằng cảm ứng |
| ↳ chạm / chạm 2 lần | Nhấp chuột / nhấp đúp |
| ↳ giữ 0,5 giây | Nhấp chuột phải |
| ↳ chạm rồi kéo | Kéo thả |
| ↳ vuốt 2 ngón | Cuộn (đổi chiều và tốc độ trong Cài đặt) |
| Nút **⌨︎** | Bàn phím iPhone gõ vào PC (có tiếng Việt), thêm phím Esc, Tab, Del, mũi tên |

## Biến iPhone thành MÀN HÌNH PHỤ

**Cách tự động (máy đã có driver Parsec Virtual Display):**
- Cách 1: chạy `pc\Chay-Man-Hinh-Phu.bat` thay cho file `.bat` thường.
- Cách 2: trong app iPhone, vào **⚙︎ Cài đặt > Tạo màn hình phụ cho iPhone** và bật công tắc.

Khi bật, chương trình PC sẽ:
1. Tạo một màn hình ảo (Windows báo có thêm một màn hình).
2. Tự chọn độ phân giải gần tỉ lệ màn iPhone nhất.
3. Truyền màn hình ảo đó sang iPhone.

Kéo cửa sổ sang **bên phải** màn hình chính là cửa sổ hiện trên iPhone. Muốn đổi vị trí thì vào Cài đặt Windows > Màn hình và kéo ô màn hình.

Tắt công tắc hoặc đóng chương trình trên PC thì màn hình ảo tự biến mất.

**Nếu không thấy màn hình phụ:**
- Cửa sổ PC hiện dòng tím `Màn hình phụ: …` cho biết lý do.
- Báo *chưa có driver*: cài Parsec (parsec.app) hoặc `parsec-vdd` (github.com/nomi-san/parsec-vdd).
- Báo *Windows chưa bật*: nhấn **Win+P** và chọn **Mở rộng** (Extend).

**Cách thủ công (driver khác):**
1. Mở PowerShell (Admin) và chạy `winget install --id=VirtualDrivers.Virtual-Display-Driver -e`.
2. Trong Cài đặt Windows, chọn *Extend*.
3. Trong app, vào ⚙︎ **Màn hình truyền** và chọn màn hình đó.

## Cài đặt trong app

| Mục | Ý nghĩa |
|---|---|
| Màn hình truyền | Chọn màn hình chính hoặc màn hình phụ của PC |
| FPS | **Tự động** = tần số quét Windows (giới hạn bởi màn iPhone), hoặc chọn 30/60/90/120/144… |
| Chất lượng | Bitrate tự động hoặc 5–60 Mbps (cao hơn thì nét hơn) |
| Độ phân giải | 100 / 75 / 50 % (thấp hơn thì mượt hơn, đỡ tốn pin) |
| Kiểu truyền | Video H.264 (khuyên dùng) hoặc ảnh JPEG (dự phòng) |
| Tỉ lệ khung hình | Vừa khít / Lấp đầy (cắt viền) / Kéo giãn |
| Chiều màn hình | Tự xoay / Luôn ngang / Luôn dọc |
| Ẩn thanh nút | Toàn màn hình; chạm 3 ngón để hiện lại |
| Hiện FPS, cho phép phóng to, giữ màn sáng | Bật/tắt |
| Điều khiển | Bật sẵn khi mở app, cuộn tự nhiên, tốc độ cuộn |

## Xử lý sự cố

| Hiện tượng | Cách xử lý |
|---|---|
| Vẫn ~10 fps, góc dưới app ghi **JPEG** | Chưa có ffmpeg, hoặc ffmpeg lỗi (xem dòng "Lưu ý" trong Cài đặt). Chạy lại `.bat` và chọn Y để tải ffmpeg. |
| *Không chạy được ffmpeg/ddagrab* | Cần Windows 10/11. Cập nhật driver card đồ hoạ. Chụp màn hình cửa sổ PC gửi Claude. |
| *Không thấy dịch vụ Apple Mobile Device* | Cài iTunes, Apple Devices hoặc 3uTools. |
| *Đã thấy iPhone. Hãy MỞ APP* | App phải đang mở trên màn hình. |
| Hình bị vỡ khối hoặc đứng hình | App tự xin khung mới. Nếu vẫn bị, giảm Chất lượng hoặc Độ phân giải. |
| Muốn mượt hơn | Độ phân giải 75% hoặc 50%. FPS **Tự động**. |

## Kỹ thuật

- **Kết nối:** PC nói chuyện với Apple Mobile Device Service (`127.0.0.1:27015`, giao thức usbmux), mở đường hầm qua cáp tới cổng 5555 của app. App chỉ nghe trên `127.0.0.1`.
- **Hình ảnh:** ffmpeg `ddagrab` (Desktop Duplication) chụp màn hình, mã hoá bằng `h264_nvenc` / `h264_qsv` / `h264_amf` / `libx264` ở chế độ độ trễ thấp, không B-frame, rồi chèn AUD để tách từng khung. iPhone giải mã bằng `AVSampleBufferDisplayLayer` (phần cứng) và hiện ngay khi nhận.
- **Gói tin:** `[4 byte độ dài][1 byte loại][dữ liệu]`.
  - PC gửi: `1` ảnh JPEG, `2` thông tin, `3` khung H.264.
  - iPhone gửi: `10` báo đã hiện, `11` chuột/phím, `12` cài đặt, `13` xin khung gốc.
