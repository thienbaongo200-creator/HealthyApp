# Healthy App

Healthy App là đồ án quản lý hồ sơ sức khỏe cá nhân, gồm ứng dụng Flutter trên điện thoại, ứng dụng Flutter chạy trên Wear OS và backend Django REST Framework dùng PostgreSQL. Bản Wear hiện tạo dữ liệu mô phỏng. Phone nhận snapshot qua HTTP, lưu vào SQLite queue rồi gửi batch lên backend bằng JWT.

> Dữ liệu Wear trong hướng dẫn này là dữ liệu mẫu, không phải số đo từ cảm biến thật hay tư vấn y tế.

## Kiến trúc hệ thống

```text
Wear OS Emulator
  └─ HTTP POST http://10.0.2.2:18080/sync
       │ X-Watch-Token + JSON snapshot
       │ adb forward: PC tcp:18080 → Phone tcp:8181
       ▼
Phone thật — Flutter
  ├─ HTTP listener 0.0.0.0:8181/sync xác thực token
  ├─ Lưu snapshot vào Mobile Offline Queue (SQLite)
  ├─ Gửi POST /api/health-measurements/batch/ bằng JWT
  └─ Tải lại dữ liệu theo profile_id đang chọn
       ▼
Django REST Framework + PostgreSQL
```

HTTP 200 từ Phone `/sync` chỉ xác nhận snapshot đã vào queue SQLite trên Phone. Kết quả đó chưa chứng minh Django đã lưu measurement. Việc gửi batch lên Django là bước riêng, dùng JWT của phiên đăng nhập Mobile.

Wear OS hiện dùng HTTP Sync có `X-Watch-Token`; project không dùng Wear Data Layer API. `adb forward` chuyển cổng từ máy tính tới Phone. Phone và máy tính cần cùng mạng Wi-Fi để Phone gọi Django qua địa chỉ LAN.

```text
HealthyApp/
├── backend/
│   ├── manage.py
│   ├── requirements.txt
│   ├── .env.example
│   ├── core/                 # Settings và URL gốc Django
│   ├── accounts/             # Tài khoản, profile, JWT
│   └── medical_records/      # Hồ sơ và health measurements
└── frontend/
    ├── lib/main.dart         # Điểm vào ứng dụng Phone
    ├── lib/main_wear.dart    # Điểm vào ứng dụng Wear OS
    ├── lib/services/         # API, auth, HTTP listener/sender, offline queue
    ├── lib/views/            # Màn hình đăng nhập, hồ sơ, dashboard
    └── lib/widgets/
```

## Phiên bản công nghệ

Bảng dưới tổng hợp thông tin đã được ghi nhận trong lần rà soát trước. **Các phiên bản và môi trường chưa được chạy kiểm tra lại trong lần cập nhật README này (`NOT VERIFIED`).** Phiên bản khai báo, phiên bản trong lockfile và phiên bản cài trên máy có thể khác nhau; constraint có `^` là khoảng tương thích.

| Công nghệ | Khai báo/cấu hình trong repo | Môi trường hoặc phiên bản resolve được ghi nhận trước đây |
|---|---|---|
| Python | `requirements.txt` không pin Python | 3.13.14 trong `backend/venv` |
| Django | `Django==6.1` trong `backend/requirements.txt` | Regression cũ chạy Django 5.2.18; một lần truy vấn `backend/venv` báo 6.1 |
| Django REST Framework | `djangorestframework==3.18.0` | 3.18.0 |
| django-cors-headers | 4.9.0 | 4.9.0 |
| djangorestframework-simplejwt | 5.5.1 | 5.5.1 |
| psycopg2-binary | 2.9.12 | 2.9.12 |
| PyJWT | 2.13.0 | 2.13.0 |
| python-dotenv | 1.1.1 trong requirements | 1.2.3 trong `backend/venv` |
| Flutter | `pubspec.lock` ghi yêu cầu Flutter `>=3.44.0` | 3.47.5 stable theo metadata SDK đã đọc trước đây |
| Dart | `pubspec.yaml` constraint `^3.12.2` | 3.13.4 theo metadata SDK đã đọc trước đây |
| Flutter packages | Constraint trong `pubspec.yaml` | `pubspec.lock` trước đây ghi `http 1.6.0`, `dio 5.11.1`, `permission_handler 12.0.3`, `flutter_secure_storage 11.2.0`, `flutter_bloc 8.1.6`, `fl_chart 1.2.0`, `file_picker 13.1.0`, `path 1.9.1`, `sqflite 2.4.5` |
| Android Gradle Plugin | `android/settings.gradle.kts` | 9.0.1 |
| Kotlin Gradle Plugin | `android/settings.gradle.kts` | 2.3.20 |
| Gradle Wrapper | `gradle-wrapper.properties` | 9.1.0 |
| Java / Android SDK | Java compile target 17; `minSdk = 28`; compile/target SDK theo Flutter config | Host Java 26.0.1; Android build chưa xác minh |
| Wear OS | Manifest khai báo watch hardware tùy chọn; không pin bản OS | Emulator/runtime chưa xác minh |
| PostgreSQL | Django dùng `django.db.backends.postgresql`; repo không pin server | Máy trước đây có PostgreSQL executable/client 18.4; chưa xác nhận kết nối database ứng dụng |

Django có điểm cần lưu ý: `requirements.txt` khai báo 6.1, trong khi lần regression trước dùng 5.2.18. Khả năng tương thích Django 6.1 không được suy ra từ kết quả chạy trên 5.2.18. `python-dotenv` cũng có chênh lệch giữa pin 1.1.1 và bản 1.2.3 từng thấy trong virtualenv. Hãy kiểm tra lại môi trường của máy đang chạy bằng `python -m django --version` và `pip show python-dotenv`.

## Yêu cầu môi trường

- Windows, macOS hoặc Linux; các lệnh minh họa dưới đây dùng PowerShell trên Windows.
- Python 3.13 và pip.
- PostgreSQL đã cài, đang chạy và có database/user cho ứng dụng.
- Flutter SDK đáp ứng constraint của `frontend/pubspec.lock`; Dart theo `frontend/pubspec.yaml`.
- Android Studio/Android SDK, ADB và Wear OS Emulator.
- Java compile target của project là 17. Java trên máy phát triển có thể khác; cần build thử trên môi trường thực tế.
- Điện thoại Android bật Wireless Debugging; Phone và máy tính cùng Wi-Fi.
- Ví dụ LAN dùng `192.168.1.4`. Hãy thay bằng IPv4 Wi-Fi hiện tại của máy tính.

## Cài đặt và khởi chạy Backend

Tạo virtualenv, cài dependencies và tạo file cấu hình local:

```powershell
Set-Location D:\HealthyApp\backend
py -3.13 -m venv venv
.\venv\Scripts\Activate.ps1
python -m pip install --upgrade pip
pip install -r requirements.txt
Copy-Item .env.example .env
```

Ví dụ kiểm tra môi trường sau khi cài (đây là lệnh kiểm tra, không phải kết quả đã chạy trong lần cập nhật này):

```powershell
python --version
python -m django --version
pip show djangorestframework python-dotenv
```

Sửa `backend/.env` bằng thông tin PostgreSQL của máy. Không đưa mật khẩu thật vào README hoặc Git. Các biến cấu hình thường dùng:

```dotenv
SECRET_KEY=<secret-key-local>
DEBUG=True
ALLOWED_HOSTS=localhost,127.0.0.1,192.168.1.4,10.0.2.2
DB_NAME=healthapp
DB_USER=healthy_user
DB_PASSWORD=<postgres-password-local>
DB_HOST=localhost
DB_PORT=5432
CORS_ALLOWED_ORIGINS=http://localhost:3000,http://127.0.0.1:3000
```

Tạo database và user PostgreSQL trước. Sau đó migrate, kiểm tra Django và khởi chạy server:

```powershell
Set-Location D:\HealthyApp\backend
.\venv\Scripts\Activate.ps1
python manage.py migrate
python manage.py check
python manage.py runserver 0.0.0.0:8000
```

Ví dụ đầu ra mong đợi khi server khởi chạy:

```text
System check identified no issues (0 silenced).
Starting development server at http://0.0.0.0:8000/
```

Đây là ví dụ, không phải log kiểm thử của lần sửa README. Phone gọi API qua `http://192.168.1.4:8000`; cần cho phép TCP 8000 qua Windows Firewall. Không commit `backend/.env`.

## Chạy Phone thật + Wear OS Emulator

### 1. Chuẩn bị Phone, Wear và token HTTP Sync

Kiểm tra thiết bị ADB. Ví dụ ID Phone đã dùng trong một phiên trước là `adb-R5CX826Q9VB-IjsOKx._adb-tls-connect._tcp` (SM S711B); ID có thể thay đổi khi kết nối lại. Wear emulator thường là `emulator-5554`.

```powershell
Set-Location D:\HealthyApp
adb devices
$phone = "adb-R5CX826Q9VB-IjsOKx._adb-tls-connect._tcp"
$wear = "emulator-5554"
adb -s $phone forward tcp:18080 tcp:8181
adb -s $phone forward --list
```

Ví dụ mapping mong đợi:

```text
adb-R5CX826Q9VB-IjsOKx._adb-tls-connect._tcp tcp:18080 tcp:8181
```

Tạo token ngẫu nhiên 32 byte (64 ký tự hex) dùng chung cho hai lần chạy. Token bên dưới chỉ là **ví dụ giả**, không dùng làm secret thật:

```powershell
$bytes = New-Object byte[] 32
$rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
$rng.GetBytes($bytes)
$syncToken = -join ($bytes | ForEach-Object { $_.ToString('x2') })
$rng.Dispose()
$syncToken
$syncToken.Length
```

Đầu ra cuối là `64`. Nếu cần ghi ví dụ định dạng token, chuỗi giả dưới đây có đúng dạng 64 ký tự hex nhưng không mang tính bí mật:

```text
0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
```

Không ghi token vừa tạo ra log chung, README hoặc repository. Mỗi binary Phone và Wear phải được build với cùng `$syncToken` và cùng `WATCH_DEVICE_IDENTIFIER`.

### 2. Chạy Flutter Mobile (`lib/main.dart`)

Đặt `$phone` và `$syncToken` trong terminal PowerShell Mobile, rồi chạy app. Ví dụ dùng LAN `192.168.1.4` và identifier `wearosdemo`:

```powershell
Set-Location D:\HealthyApp\frontend
$phone = "adb-R5CX826Q9VB-IjsOKx._adb-tls-connect._tcp"
$syncToken = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" # token giả cho ví dụ
flutter pub get
flutter run -d $phone -t lib/main.dart `
  --dart-define=API_BASE_URL=http://192.168.1.4:8000/api `
  --dart-define=PHONE_SYNC_PORT=8181 `
  --dart-define=WATCH_DEVICE_IDENTIFIER=wearosdemo `
  --dart-define="WATCH_SYNC_TOKEN=$syncToken"
```

Trong lần chạy thật, thay token giả bằng token vừa sinh ở bước trước. Đăng nhập rồi mở Dashboard. Listener mong đợi log:

```text
[Phone] HTTP sync listener ready on 0.0.0.0:8181/sync.
```

Trong màn hình Devices, ghép identifier `wearosdemo` với đúng hồ sơ. Identifier trên Wear phải khớp chính xác.

### 3. Chạy Flutter Wear OS (`lib/main_wear.dart`)

Mở Wear OS Emulator trong Android Studio, rồi chạy entrypoint Wear. `10.0.2.2` là địa chỉ host từ Android Emulator; ADB forward chuyển host port 18080 tới Phone port 8181.

```powershell
Set-Location D:\HealthyApp\frontend
$wear = "emulator-5554"
$syncToken = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" # cùng token với Phone
flutter run -d $wear -t lib/main_wear.dart `
  --dart-define=USE_MOCK_WEAR_OS=true `
  --dart-define=WATCH_DEVICE_IDENTIFIER=wearosdemo `
  --dart-define=WATCH_SYNC_URL=http://10.0.2.2:18080/sync `
  --dart-define="WATCH_SYNC_TOKEN=$syncToken"
```

Thay token giả bằng token vừa sinh. Luồng này dùng HTTP Sync có `X-Watch-Token`, không dùng Wear Data Layer API và không cần `adb reverse`.

### 4. Test chức năng ngắt kết nối WearOS

Khi emulator-5554 đã device và Wear OS đang gửi mẫu định kỳ, gỡ port forward 18080 để làm đứt đường gửi từ emulator tới listener 8181 trên Phone:

``` powershell
$phone = "adb-R5CX826Q9VB-IjsOKx._adb-tls-connect._tcp"
adb -s $phone forward --remove tcp:18080
```

Quan sát log Wear OS 1–2 nhịp để thấy báo lỗi kết nối/thử lại và giữ mẫu trong WatchPendingQueue với cùng idempotency_key. Sau đó mở lại cổng forward:

```powershell
adb -s $phone forward tcp:18080 tcp:8181
adb -s $phone forward --list
```

### 5. Đối chiếu payload và kết quả đồng bộ

Wear gửi snapshot tới Phone. Các số liệu và key dưới đây chỉ là dữ liệu minh họa:

```json
{
  "heart_rate": 75,
  "steps": 120,
  "calories": 4.8,
  "activity_state": "active",
  "measured_at": "2026-11-27T10:00:00Z",
  "device_identifier": "wearosdemo",
  "idempotency_key": "00000000-0000-4000-8000-000000000001"
}
```

Phone trả HTTP 200 khi snapshot đã được lưu vào Mobile SQLite queue:

```text
Response status = 200
{"status":"success","message":"Measurement saved to the mobile sync queue."}
[Phone] /sync accepted; sample saved to the mobile queue.
```

Đây mới là xác nhận Wear → Phone. Sau đó Mobile tạo các measurement có `device_id`, `profile_id` và key riêng cho từng loại rồi gửi batch bằng JWT:

```http
POST /api/health-measurements/batch/ HTTP/1.1
Authorization: Bearer <mobile-access-token>
Content-Type: application/json
```

Ví dụ response thành công minh họa cho một snapshot được tách thành ba measurements:

```json
{
  "status": "success",
  "received_count": 3,
  "created_count": 3,
  "duplicate_count": 0,
  "rejected_count": 0,
  "retry_count": 0,
  "results": [
    {"idempotency_key":"00000000-0000-4000-8000-000000000001_heart_rate","status":"ĐÃ_TẠO","measurement_id":"<server-id-1>"},
    {"idempotency_key":"00000000-0000-4000-8000-000000000001_steps","status":"ĐÃ_TẠO","measurement_id":"<server-id-2>"},
    {"idempotency_key":"00000000-0000-4000-8000-000000000001_calories","status":"ĐÃ_TẠO","measurement_id":"<server-id-3>"}
  ]
}
```

Đối chiếu riêng log Django, ví dụ:

```text
POST /api/health-measurements/batch/ HTTP/1.1" 200
```

HTTP status 200 một mình chưa cho biết từng item được tạo, trùng, từ chối hay cần thử lại; hãy xem `created_count`, `duplicate_count`, `rejected_count`, `retry_count` và `results`. Cả log và JSON trên chỉ minh họa định dạng, chưa được xác minh bằng lần chạy trong lượt cập nhật này.

## API chính

Các endpoint được đăng ký trong `backend/core/urls.py` và URL của từng app:

| Method | Endpoint | Mục đích | Quyền |
|---|---|---|---|
| `POST` | `/api/auth/register/` | Tạo tài khoản | Công khai |
| `POST` | `/api/auth/login/` | Đăng nhập, trả JWT | Công khai |
| `PATCH` | `/api/auth/profile/` | Cập nhật profile hiện tại | JWT |
| `POST` | `/api/auth/logout/` | Logout/revoke refresh token | JWT |
| `POST` | `/api/auth/token/refresh/` | Cấp access token mới | Refresh token |
| `GET`, `POST` | `/api/medical/measurements/` | Đọc/tạo measurement theo quyền hồ sơ | JWT |
| `GET`, `PUT`, `PATCH`, `DELETE` | `/api/medical/measurements/<id>/` | Đọc/sửa/xóa measurement theo quyền hồ sơ | JWT |
| `POST` | `/api/health-measurements/batch/` | Tạo batch measurement | JWT |

Flutter đăng nhập qua `POST /api/auth/login/` với JSON `{"email":"<email>","password":"<password>"}`; `LoginView` tùy chỉnh nhận email/password. Lỗi kết nối và HTTP được ghi dưới tag `LoginScreen`; xem bằng `flutter logs -d <phone-device-id>`. Không ghi password hoặc JWT vào log. Measurement gồm loại, value, unit, `measured_at`, có thể có `start_time`/`end_time`, `device_id` và `idempotency_key`. Batch nhận tối đa 100 measurement; danh sách measurement được phân trang. Backend lọc theo quyền hồ sơ và dùng cặp profile + idempotency key để chống tạo trùng khi gửi lại.

## Kiểm tra Flutter

Chạy từ `frontend/`. Ví dụ đầy đủ trong PowerShell:

```powershell
Set-Location D:\HealthyApp\frontend
flutter analyze
flutter test
```

Lệnh chỉ chạy kiểm tra; không mặc định PASS. Khi xác minh, lưu lại output thực tế, Flutter/Dart version và mã thoát của từng lệnh. Trong lần cập nhật README này, các lệnh trên chưa được chạy (`NOT VERIFIED`). Ví dụ dạng output cần ghi nhận (minh họa, không phải kết quả hiện tại):

```text
Analyzing frontend...
No issues found!

00:00 +<số test>: All tests passed!
```

## Kiểm tra kết nối LAN và log

Lấy IPv4 của Wi-Fi bằng `ipconfig`, rồi kiểm tra Django từ máy tính. Ví dụ dùng `192.168.1.4`:

```powershell
ipconfig
Test-NetConnection -ComputerName 192.168.1.4 -Port 8000
curl.exe -i http://192.168.1.4:8000/api/auth/login/
```

`405 Method Not Allowed` khi gọi GET vào endpoint login vẫn có thể cho biết server đã nhận được request. Trên Phone, thử mở `http://192.168.1.4:8000/` bằng trình duyệt. Nếu máy tính truy cập được nhưng Phone không truy cập được, kiểm tra Windows Firewall, mạng Wi-Fi guest và AP/client isolation. `localhost` trên Phone trỏ về Phone, không phải máy tính. `API_BASE_URL` là compile-time define; giá trị `10.0.2.2` dành cho Android Emulator, còn Phone thật cần IPv4 LAN của PC.

Xem log ứng dụng bằng ID thiết bị:

```powershell
$phone = "adb-R5CX826Q9VB-IjsOKx._adb-tls-connect._tcp"
flutter logs -d $phone
adb -s $phone logcat | Select-String 'ApiService|LoginScreen|CLEARTEXT|SocketException|Connection refused|/sync'
```

Các dấu hiệu cần phân biệt:

```text
Phone: HTTP sync listener ready on 0.0.0.0:8181/sync
Wear: Response status = 200                 # Phone đã nhận vào local queue
Django: POST /api/health-measurements/batch/ # xem JSON counts/results để biết server xử lý
```

Đây là mẫu đối chiếu log, không phải log thu được trong lần cập nhật này. Không in `X-Watch-Token`, password hoặc JWT ra log.

## Ghi chú triển khai và bảo mật

- HTTP và `android:usesCleartextTraffic="true"` phục vụ phát triển trong LAN. Khi triển khai thật cần HTTPS và cấu hình Android Network Security phù hợp.
- `DEBUG=True` và host LAN chỉ dùng khi phát triển. Khi triển khai cần tắt debug, giới hạn `ALLOWED_HOSTS`/CORS và quản lý secret ngoài Git.
- CORS áp dụng cho trình duyệt/Flutter Web; Flutter Android native không dùng chính sách CORS của trình duyệt.
- Wear OS hiện tạo dữ liệu mô phỏng, không phải dữ liệu cảm biến thật.
- Không commit `backend/.env`, mật khẩu, token, khóa ký ứng dụng hoặc tài liệu cá nhân.

### Tài khoản mẫu

Tài khoản mẫu đã dùng trong tài liệu dự án: Admin `thienbaongo200@gmail.com`; Demo `thienbaongo123@gmail.com`. Mật khẩu không được lưu trong README; dùng thông tin được cấp riêng hoặc đăng ký tài khoản test mới. Nếu các mật khẩu cũ từng commit ở README, hãy đổi chúng trước khi tiếp tục dùng. Không dùng dữ liệu sức khỏe thật khi kiểm thử.

## License

Dự án phục vụ mục đích học tập và quản lý sức khỏe cá nhân.
