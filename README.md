# Màn hình PC → iPhone qua cáp USB (không cần mạng)

Truyền thẳng màn hình máy tính Windows sang iPhone bằng **dây cáp**: không cần WiFi, không cần Điểm truy cập cá nhân, không cần Internet. Game cloud hay mạng của PC không bị ảnh hưởng gì.

Bộ này có 2 phần:

| Thư mục | Chạy ở đâu | Vai trò |
|---|---|---|
| `pc/` | Máy tính Windows | Chụp màn hình rồi gửi qua cáp. Dùng đúng dịch vụ Apple Mobile Device mà iTunes và 3uTools cũng dùng. |
| `ios/` | iPhone (app **"Màn hình PC"**) | Nhận hình qua cáp và hiển thị. Cảm ứng được gửi ngược về PC để điều khiển chuột và bàn phím. |

---

## BƯỚC 1: Đóng gói app iPhone (làm 1 lần, không cần máy Mac)

App iPhone phải được biên dịch trên macOS. Máy macOS miễn phí của **GitHub Actions** sẽ làm việc này cho bạn.

1. Tạo tài khoản miễn phí ở https://github.com nếu bạn chưa có.
2. Cài **Git for Windows** (https://git-scm.com) nếu VS Code báo chưa có Git.
3. Mở thư mục `D:\ScreenShareCable` bằng **VS Code**: File > Open Folder.
4. **Chuyển file cấu hình build vào đúng chỗ.** Trong VS Code, chuột phải vào vùng trống của khung Explorer, chọn *New Folder* và gõ `.github/workflows` (nếu đã thấy sẵn thư mục này thì bỏ qua). Sau đó kéo file `build-ipa.yml` ở thư mục gốc vào thư mục `.github/workflows` vừa tạo. GitHub chỉ chạy build khi file nằm ở `.github/workflows/build-ipa.yml`.
5. Bấm biểu tượng **Source Control** ở thanh bên trái, chọn **Publish to GitHub**, rồi chọn *private* hoặc *public* đều được. Đăng nhập GitHub khi VS Code hỏi.
6. Vào trang repo trên GitHub, mở tab **Actions**. Chờ bước *Build iPhone app (IPA)* hiện dấu ✓ xanh, mất khoảng 5–10 phút.
7. Bấm vào lần chạy đó, kéo xuống phần **Artifacts**, tải **USBScreen-ipa** về rồi giải nén để lấy file **`USBScreen.ipa`**.

> Nếu bước build bị ✗ đỏ, bấm vào bước bị đỏ, copy phần log lỗi và gửi cho Claude để sửa.

## BƯỚC 2: Cài app vào iPhone

**Cách A: Sideloadly (khuyên dùng)**
1. Tải Sideloadly tại https://sideloadly.io. Sideloadly cần iTunes và iCloud **bản tải từ web Apple**, không phải bản trên Microsoft Store.
2. Cắm iPhone vào máy, kéo `USBScreen.ipa` vào Sideloadly, nhập Apple ID của bạn rồi bấm **Start**.

**Cách B: 3uTools.** Nếu 3uTools của bạn có chức năng ký và cài IPA bằng Apple ID thì dùng chức năng đó với `USBScreen.ipa`.

**Sau khi cài, làm trên iPhone:**
- Vào **Cài đặt > Cài đặt chung > Quản lý VPN & thiết bị**, chọn Apple ID của bạn, bấm **Tin cậy**.
- Với iOS 16 trở lên: vào **Cài đặt > Quyền riêng tư & Bảo mật > Chế độ nhà phát triển**, bật lên rồi khởi động lại máy.

> Apple ID miễn phí chỉ cho app chạy **7 ngày**. Hết hạn thì cài lại bằng Sideloadly, khoảng 1 phút, không cần build lại.

## BƯỚC 3: Sử dụng

1. Cắm cáp iPhone vào PC, mở khoá iPhone, bấm **Tin cậy** (Trust) nếu iPhone hỏi.
2. Mở app **Màn hình PC** trên iPhone.
3. Trên PC, nhấp đúp `pc\Chay-Truyen-Qua-Cap.bat`. Khi thấy dòng xanh **ĐANG TRUYỀN** là hình đã sang iPhone.
   - Thanh tiêu đề cửa sổ hiện số khung hình mỗi giây (fps) và tốc độ truyền.
   - Bạn có thể mở app và chạy chương trình theo thứ tự nào cũng được, hai bên tự kết nối lại khi rút ra cắm vào.

**Thao tác trên iPhone**

| Thao tác | Tác dụng |
|---|---|
| Chụm 2 ngón | Phóng to (ở chế độ xem) |
| Chạm 1 lần | Ẩn/hiện thanh nút (ở chế độ xem) |
| Chạm 3 ngón | Ẩn/hiện thanh nút (ở mọi chế độ) |
| Nút **Điều khiển** | Bật/tắt điều khiển PC bằng cảm ứng |
| ↳ chạm / chạm 2 lần nhanh | Nhấp chuột / nhấp đúp |
| ↳ giữ 0,5 giây | Nhấp chuột phải |
| ↳ chạm rồi kéo | Kéo thả |
| ↳ vuốt 2 ngón lên/xuống | Cuộn |
| Nút **⌨︎** | Mở bàn phím iPhone để gõ vào PC (gõ được tiếng Việt). Có thêm phím Esc, Tab, Del và phím mũi tên. |

**Tuỳ chỉnh:** thêm các tuỳ chọn vào cuối dòng `powershell` trong file `.bat`.

```
-Quality 60    chất lượng ảnh 10-95 (thấp = mượt hơn)
-Scale 0.75    thu nhỏ ảnh (màn 2K/4K nên dùng 0.5-0.6)
-Fps 30        số khung hình tối đa mỗi giây
-Screen 1      chọn màn hình thứ 2
-NoControl     chỉ xem, không cho iPhone điều khiển PC
```

## Xử lý sự cố

| Thông báo trên PC | Cách xử lý |
|---|---|
| *Không thấy dịch vụ Apple Mobile Device* | Cài iTunes, Apple Devices hoặc 3uTools. Mở `services.msc` và kiểm tra **Apple Mobile Device Service** có đang chạy không. |
| *Chưa thấy iPhone* | Mở khoá iPhone và bấm Tin cậy. Thử cáp khác hoặc cổng USB khác. |
| *Đã thấy iPhone. Hãy MỞ APP* | App phải **đang mở trên màn hình**, vì iOS dừng app chạy nền. |
| Hình giật | Thêm `-Scale 0.6` hoặc `-Quality 45`. |
| Màn hình đen lúc hiện bảng UAC hoặc màn hình khoá | Bình thường: Windows không cho chụp các màn hình bảo mật này. |

## Cách hoạt động (kỹ thuật)

- App iPhone mở cổng TCP **5555** chỉ trên `127.0.0.1`, nên không nhận kết nối nào từ mạng.
- Chương trình PC nói chuyện với dịch vụ Apple Mobile Device ở `127.0.0.1:27015` (giao thức *usbmux*). Nó gửi lệnh `ListDevices` để tìm iPhone, rồi gửi `Connect` tới cổng 5555. Từ đó dữ liệu đi qua cáp USB.
- Định dạng gói tin: `[4 byte độ dài][1 byte loại][dữ liệu]`.
  - PC gửi ảnh JPEG.
  - iPhone báo "đã hiển thị" sau mỗi ảnh, để PC không gửi dồn và giữ độ trễ thấp.
  - iPhone gửi lệnh chuột/phím dạng `t=click&x=0.5&y=0.5`.
