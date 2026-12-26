# Kết quả kiểm chứng runtime — SS11 Bài 02

Mọi kết quả dưới đây là lệnh **đã thực thi thật** trên máy trạm openSUSE (rootless Docker Engine) ngày 26/12/2026, không phải kịch bản giả định.

## 1. Môi trường & cô lập tài nguyên

| Hạng mục | Giá trị thực tế |
|---|---|
| RAM / Disk | `15Gi` RAM (khoảng `5.4Gi` available), `326G` trống trên `/home` |
| Docker context | rootless `unix:///run/user/1000/docker.sock` (`DOCKER_HOST` đặt cho phiên làm việc; không sửa cấu hình toàn cục) |
| Cổng host trước khi chạy | `8080` **đang bị `gunicorn` (bài khác) chiếm**; `80`, `3000`, `18081` trống |
| Containers khác đang chạy | `rikkei-ss17-bai01-kibana`, `rikkei-ss17-bai01-elasticsearch`, `mam-flash-mssql` — **không đụng tới** |
| Exercise 01 | Đã hoàn thành (commit `8f46631`, 11 ảnh, README/đã đẩy lên `md05_ss11_bai_01`); tái sử dụng source frontend đã commit, **không sửa workspace bài 01** |
| Compose project | `rikkei-ss11-bai02`; chỉ publish `127.0.0.1:18081->80/tcp` |

## 2. Nguồn gốc mã nguồn & khai báo fixture

- Frontend React: kế thừa từ `md05_ss11_bai_01/frontend` (snapshot đã commit `8f46631`), điều chỉnh tên upstream thành `rikkei-ss11-bai02-frontend`, bổ sung điều hướng `/`, `/about`, `/products` và marker `frontend-route` do server chèn vào `index.html` khi SPA fallback.
- Backend: **fixture backend giáo dục tự xây dựng** (`backend/server.js`, Node.js `node:22-alpine`, không dependency), lắng nghe `127.0.0.1:8080`, cung cấp `/api/health`, `/api/products`, `/api/request-info`, `POST /api/echo`. **Đây không phải API Gateway production** (không service discovery, auth, rate limit, database hay business logic); nó được tạo vì không tìm thấy API Gateway độc lập có thể chạy riêng trong các bài học trước mà không kéo theo microservice/hạ tầng khác.

## 3. Cấu hình & cổng lắng nghe

```bash
docker compose -p rikkei-ss11-bai02 config -q
docker compose -p rikkei-ss11-bai02 up -d --build
docker compose -p rikkei-ss11-bai02 exec -T nginx nginx -t
docker compose -p rikkei-ss11-bai02 exec -T nginx netstat -tlnp
docker compose -p rikkei-ss11-bai02 ps
```

- `config -q`: OK; `nginx -t`: `syntax is ok`, `test is successful`.
- Trong namespace mạng dùng chung: `0.0.0.0:80` (nginx), `127.0.0.1:3000` (frontend), `127.0.0.1:8080` (backend).
- Truy cập trực tiếp từ namespace: `backend 127.0.0.1:8080/api/health -> HTTP 200`, `frontend 127.0.0.1:3000/frontend-health -> HTTP 200`.

## 4. Định tuyến tích cực qua Nginx (`BASE_URL=http://127.0.0.1:18081`)

| Request | Status | `X-Upstream-App` | Nội dung định danh |
|---|---|---|---|
| `/` | 200 | `rikkei-ss11-bai02-frontend` | `frontend-route="/"`, tiêu đề `Rikkei E-Commerce` |
| `/about` | 200 | `rikkei-ss11-bai02-frontend` | `frontend-route="/about"` |
| `/products` | 200 | `rikkei-ss11-bai02-frontend` | `frontend-route="/products"` |
| `/api/health` | 200 | `rikkei-ss11-bai02-backend` | `service: "api-gateway"`, `path: "/api/health"` |
| `/api/products` | 200 | `rikkei-ss11-bai02-backend` | `path: "/api/products"`, `count: 3` |
| `/api/products?id=1` | 200 | `rikkei-ss11-bai02-backend` | `path: "/api/products"`, `query: {"id": "1"}`, `count: 1` |
| `/api/request-info` | 200 | `rikkei-ss11-bai02-backend` | `path: "/api/request-info"`, `peerAddress`, `headers` |
| `POST /api/echo` | 200 | `rikkei-ss11-bai02-backend` | `method: "POST"`, `body: {"probe":"ss11-bai02","n":42}` |

Không có redirect 301/302 nào thay thế reverse proxy trên các path bắt buộc. Biên `/api` → 301 tự động nối `/` của Nginx; `/api/` → backend (404 endpoint); `/apiXYZ` → frontend.

Trình duyệt thật (agent-browser/Chromium) đã mở `http://127.0.0.1:18081/` (React render đầy đủ, ảnh `05_frontend_browser_access.png`) và `http://127.0.0.1:18081/api/health` (JSON backend, ảnh `docs/api-browser-access.png`) — cả hai dịch vụ truy cập qua **cùng một endpoint Nginx**.

## 5. Chuyển tiếp header & thử nghiệm bẫy X-Forwarded-For

Xem chi tiết tại `docs/header-verification-report.md`. Tóm tắt thực đo:

- `curl -H 'Host: ecommerce.test' .../api/request-info` → `host: "ecommerce.test"`, `x-real-ip: "172.19.0.1"`, `x-forwarded-for: "172.19.0.1"`, `x-forwarded-proto: "http"`, `path: "/api/request-info"`, `peerAddress: "127.0.0.1"`.
- Nginx access log ghi `$remote_addr = 172.19.0.1` (bridge gateway của rootless port-forward), **không** phải IP bên ngoài của máy vật lý.
- Phase B (bỏ `X-Forwarded-For` khỏi `/api/`, `nginx -t` + reload riêng Nginx của bài): `x-forwarded-for: null`, `x-real-ip: "172.19.0.1"`, `peerAddress: "127.0.0.1"` (không đổi).
- Phase C: khôi phục `X-Forwarded-For`, xác minh lại `172.19.0.1` và `nginx -t` OK.

## 6. Kiểm tra cô lập luồng (bổ sung, không bắt buộc)

Chỉ dừng/khởi động lại container của riêng bài:

1. `docker compose -p rikkei-ss11-bai02 stop backend` → `/` vẫn HTTP 200; `/api/health` → **HTTP 502 Bad Gateway**.
2. `start backend` → `/api/health` HTTP 200 sau khi tiến trình Node kịp bind (lần kiểm tra ngay lập tức sau `start` từng trả 502 trong tích tắc; đã xác nhận phục hồi 200 bằng `scripts/verify-routing.sh`).
3. `stop frontend` → `/api/products` vẫn HTTP 200; `start frontend` → `/` phục hồi HTTP 200.
4. Không container nào khác bị dừng.

## 7. Script xác minh tự động

`bash scripts/verify-routing.sh` — 24 assertion PASS, exit code 0, bao gồm: `nginx -t`, cấu hình cuối còn hiệu lực, kết nối trực tiếp hai upstream, ba route frontend (header + marker), ba route API (service + prefix), giữ nguyên prefix/query, POST method/body, Host/X-Real-IP/X-Forwarded-For/X-Forwarded-Proto, TCP peer, không redirect trên các path chính.

## 8. Ảnh chứng cứ & SHA-256

11 ảnh chụp chân thực bằng Kitty + `grim` trên workspace riêng 28 (10 ảnh terminal) và Chromium/agent-browser (1 ảnh trình duyệt); không chụp cửa sổ agent, mật khẩu hay token. Xem `homework/session_11/exercise_02/screenshots.sha256`:

```text
0862c56d...  01_nginx_path_routing_configuration.png
5f5a4048...  02_nginx_configuration_valid.png
9c190bb4...  03_frontend_backend_listening_ports.png
4d678783...  04_frontend_routes_verified.png
a401630a...  05_frontend_browser_access.png
950d8571...  06_api_gateway_routes_verified.png
cd79c46a...  07_api_path_query_preserved.png
ea457cb0...  08_forwarded_headers_verified.png
8f4f0960...  09_without_x_forwarded_for.png
30d12c49...  10_forwarded_headers_restored.png
0b2f8b1d...  11_routing_verification_summary.png
```

## 9. Hạn chế đã ghi nhận

- Địa chỉ `$remote_addr` là `172.19.0.1` do cơ chế port-forward của rootless Docker; đây không phải IP client ngoài mạng vật lý. Đây là hành vi môi trường có chủ đích, đã báo cáo trung thực.
- Backend là fixture giáo dục, không phải API Gateway production.
- `/api` (không dấu `/`) nhận 301 tự động của Nginx do giữ đúng hai primary location block theo yêu cầu; không ảnh hưởng tới `/api/*` bắt buộc.
- Trong lần thử nghiệm đầu tiên, `nginx -s reload` có độ trễ khiến request ngay sau reload vẫn đi qua worker cũ; script `header-trap-experiment.sh` đã thêm `sleep 1` sau reload và assert kết quả Phase B/C để loại bỏ race condition này.
