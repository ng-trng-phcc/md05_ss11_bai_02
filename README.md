# Rikkei DevOps — Module 05 / Session 11 / Bài 02: Nginx Path-Based Routing (Frontend & API Gateway)

Repo: `md05_ss11_bai_02` · Branch: `main` · Release: `ss11-bai-02`

Bài tập triển khai **định tuyến theo đường dẫn (path-based routing)** với Nginx làm điểm vào duy nhất: `/api/*` đi tới API Gateway trên `localhost:8080`, mọi đường dẫn còn lại đi tới React frontend trên `localhost:3000`. Toàn bộ đã được **chạy thật, xác minh bằng assertion và chụp ảnh chứng cứ chân thực** trên rootless Docker Engine.

---

## 1. Yêu cầu bài tập

- Một endpoint duy nhất phía ngoài (Nginx, cổng nội bộ 80) cho cả frontend lẫn API.
- Đúng hai primary `location` blocks: `/api/` → `127.0.0.1:8080`; `/` → `127.0.0.1:3000`.
- Bảo toàn tiền tố `/api/` và query string; chuyển tiếp bình thường phương thức/body HTTP.
- Thiết lập `Host`, `X-Real-IP`, `X-Forwarded-For`, `X-Forwarded-Proto`.
- Trả lời câu hỏi bẫy về `X-Forwarded-For` bằng **thí nghiệm đối chiếu có bật/tắt thật**.
- Cô lập hoàn toàn khỏi các bài SS11/SS15/SS16/SS17 khác (workspace, project Compose, container, mạng, cổng host riêng).

## 2. Nguồn gốc mã nguồn & khai báo fixture (minh bạch)

| Thành phần | Nguồn gốc |
|---|---|
| Frontend React | Kế thừa từ **bài 01 đã hoàn thành và commit** (`md05_ss11_bai_01`, commit `8f46631`), chỉ điều chỉnh nhận diện upstream, thêm điều hướng `/`, `/about`, `/products` và marker `frontend-route` do `frontend/server.js` chèn khi SPA fallback. Không sửa workspace bài 01. |
| Backend API | **Fixture backend giáo dục tự xây dựng** (`backend/server.js`, Node.js 22 Alpine, không dependency). Lắng nghe `127.0.0.1:8080`, cung cấp `/api/health`, `/api/products`, `/api/request-info`, `POST /api/echo`, trả JSON lấy từ request thực tế và báo riêng `peerAddress` (`req.socket.remoteAddress`). |

> **Lưu ý quan trọng:** fixture backend này **không phải API Gateway production** (không service discovery, xác thực, rate limiting, database hay logic nghiệp vụ). Nó được tạo để kiểm chứng hành vi reverse proxy một cách độc lập, vì không có API Gateway sẵn trong coursework trước có thể chạy riêng mà không kéo theo nhiều microservice/hạ tầng khác.

## 3. Kiến trúc

```text
                       HTTP Client (curl / trình duyệt)
                            |  http://127.0.0.1:18081
                         Port 80 (Nginx)
                         /            \
                  /api/*                Other paths
                     |                       |
              localhost:8080           localhost:3000
                     |                       |
             API Gateway fixture       React Frontend
             (rikkei-ss11-bai02-backend) (rikkei-ss11-bai02-frontend)

   Chia sẻ network namespace: network_mode: "service:nginx"
```

Chỉ Nginx publish `127.0.0.1:${PROXY_HOST_PORT:-18081}:80` (loopback-only). Frontend/backend **không** publish cổng ra host. Cổng `8080` trên máy vật lý đang bị tiến trình khác (`gunicorn`) sử dụng, nên việc giữ backend ở `127.0.0.1:8080` trong namespace riêng tránh xung đột.

Chi tiết: [`docs/routing-architecture.md`](docs/routing-architecture.md).

## 4. Cấu hình Nginx (`nginx/default.conf`)

```nginx
server {
    listen 80 default_server;
    server_name _;

    location /api/ {
        proxy_pass http://127.0.0.1:8080;

        proxy_http_version 1.1;

        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }

    location / {
        proxy_pass http://127.0.0.1:3000;

        proxy_http_version 1.1;

        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
```

### Giải thích hai location block

- `location /api/` là prefix dài nhất cho mọi URI bắt đầu bằng `/api/` → `127.0.0.1:8080`.
- `location /` là catch-all cho mọi đường dẫn còn lại → `127.0.0.1:3000`; SPA tự fallback về `index.html` cho `/`, `/about`, `/products`, **không** đẩy `/api/` về frontend.

### Bảo toàn đường dẫn & ý nghĩa dấu `/` cuối của `proxy_pass`

| Cấu hình | `/api/products?id=1` gửi tới backend |
|---|---|
| `proxy_pass http://127.0.0.1:8080;` (được dùng) | `/api/products?id=1` — giữ nguyên `/api/` và query |
| `proxy_pass http://127.0.0.1:8080/;` (không dùng) | `/products?id=1` — phần `/api/` bị thay bằng `/` |

Theo `ngx_http_proxy_module`, `proxy_pass` **không có URI** chuyển nguyên request URI gốc; `proxy_pass` **có URI** thay thế phần URI khớp location. Vì vậy tuyệt đối không thêm `/` sau `8080`.

### Biên của `/api`, `/api/`, `/apiXYZ` (không đồng nhất)

- `/api/` → khớp `/api/` → backend.
- `/api` → Nginx trả **301 Moved Permanently** nối thêm `/` (cơ chế tự động của prefix location kết thúc bằng `/` với `proxy_pass`), không phải redirect thay reverse proxy cho `/api/*`.
- `/apiXYZ` → không khớp `/api/` (thiếu `/`), rơi vào `location /` → frontend.

### `$host` hay `$http_host`?

Cấu hình dùng `$host` theo mẫu đề bài: lấy host từ `Host` nhưng **bỏ port**. Request kiểm soát `Host: ecommerce.test` → backend nhận `ecommerce.test`. Nếu ứng dụng thực cần giữ **nguyên** `Host` kèm port do client gửi (ví dụ sinh URL tuyệt đối đúng port), nên dùng `$http_host` (hoặc `map` fallback về `$host` khi rỗng), đồng thời giới hạn danh sách host hợp lệ để tránh lạm dụng header.

## 5. Chuyển tiếp header, peer thực tế & câu hỏi bẫy

Các giá trị **thực đo** với `curl -sS -H 'Host: ecommerce.test' http://127.0.0.1:18081/api/request-info`:

```json
{
  "service": "api-gateway",
  "method": "GET",
  "path": "/api/request-info",
  "query": {},
  "peerAddress": "127.0.0.1",
  "headers": {
    "host": "ecommerce.test",
    "x-real-ip": "172.19.0.1",
    "x-forwarded-for": "172.19.0.1",
    "x-forwarded-proto": "http"
  }
}
```

- **Backend immediate TCP peer: `127.0.0.1`** (Nginx → backend trong cùng network namespace), độc lập với forwarded header.
- **Địa chỉ Nginx quan sát được (`$remote_addr`): `172.19.0.1`** — gateway bridge của cơ chế port-forward rootless Docker `127.0.0.1:18081 -> :80`; **không** phải IP bên ngoài của máy vật lý. Đây là `X-Real-IP` và là giá trị `$proxy_add_x_forwarded_for` nối vào khi client không gửi sẵn XFF.

### Thí nghiệm đối chiếu A / B / C (`scripts/header-trap-experiment.sh`)

| Trường | A: bật XFF | B: bỏ chỉ thị XFF khỏi `/api/` | C: khôi phục |
|---|---|---|---|
| `peerAddress` (backend TCP peer) | `127.0.0.1` | `127.0.0.1` | `127.0.0.1` |
| `$remote_addr` ( Nginx access log) | `172.19.0.1` | `172.19.0.1` | `172.19.0.1` |
| `X-Real-IP` | `172.19.0.1` | `172.19.0.1` | `172.19.0.1` |
| `X-Forwarded-For` | `172.19.0.1` | **vắng mặt (`null`)** | `172.19.0.1` |
| `Host` / `X-Forwarded-Proto` | `ecommerce.test` / `http` | `ecommerce.test` / `http` | `ecommerce.test` / `http` |

**Đáp án câu hỏi bẫy:** Khi không có forwarded client-address info, backend thấy **IP của kết nối reverse proxy tức thời** — trong kiến trúc localhost này là **`127.0.0.1`** (nếu tách namespace thì là địa chỉ bridge của proxy). `X-Forwarded-For` chỉ là thông tin tầng ứng dụng về client gốc/chuỗi proxy, **không làm đổi TCP peer**; `X-Real-IP` là cơ chế riêng và vẫn tồn tại khi bỏ XFF; `$proxy_add_x_forwarded_for` nối thêm `$remote_addr` vào chuỗi có sẵn mà **không xác thực** entry do client tự gửi (đã đo: gửi `203.0.113.7` → nhận `"203.0.113.7, 172.19.0.1"`).

**Bảo mật:** chỉ tin forwarded header từ **proxy được tin cậy rõ ràng** (`127.0.0.1` hoặc dải IP cụ thể; tham khảo `set_real_ip_from` / `real_ip_header` / `real_ip_recursive` trong `ngx_http_realip_module`); không `set_real_ip_from 0.0.0.0/0`; không echo `Authorization`, `Cookie`, token. Backend chỉ trả allowlist 4 header vô hại.

Chi tiết: [`docs/header-verification-report.md`](docs/header-verification-report.md) · [`docs/research-notes.md`](docs/research-notes.md).

## 6. Kết quả kiểm chứng runtime

- `docker compose -p rikkei-ss11-bai02 config -q` → OK; `nginx -t` → `syntax is ok`, `test is successful`.
- Cổng trong namespace dùng chung: `0.0.0.0:80` (nginx), `127.0.0.1:3000` (frontend), `127.0.0.1:8080` (backend); host chỉ `127.0.0.1:18081->80/tcp`.
- `bash scripts/verify-routing.sh` → **24 assertion PASS**, exit code 0 (bao gồm `nginx -t`, cấu hình cuối, hai upstream trực tiếp, 3 route frontend, 3 route API, giữ `/api/` + query, POST body, 4 header forwarding, TCP peer, không redirect).
- Thử nghiệm bổ sung: dừng riêng backend → `/` vẫn 200, `/api/health` → 502; khởi động lại → 200; dừng riêng frontend → `/api/products` vẫn 200; khôi phục cả hai.
- Trình duyệt thật (Chromium): mở `/` (React render) và `/api/health` (JSON backend) qua **cùng một endpoint** `http://127.0.0.1:18081`.
- Toàn bộ lệnh đã chạy: [`homework/session_11/exercise_02/linux_commands.txt`](homework/session_11/exercise_02/linux_commands.txt); báo cáo đầy đủ: [`docs/verification-results.md`](docs/verification-results.md).

## 7. Ảnh chứng cứ (chân thực)

| # | Ảnh | Nội dung |
|---|---|---|
| 01 | ![Cấu hình định tuyến](homework/session_11/exercise_02/01_nginx_path_routing_configuration.png) | `nginx/default.conf` trong Kitty |
| 02 | ![Nginx hợp lệ](homework/session_11/exercise_02/02_nginx_configuration_valid.png) | `config -q`, `nginx -t`, server block hiệu lực |
| 03 | ![Cổng lắng nghe](homework/session_11/exercise_02/03_frontend_backend_listening_ports.png) | `netstat -tlnp` trong namespace dùng chung |
| 04 | ![Route frontend](homework/session_11/exercise_02/04_frontend_routes_verified.png) | `/`, `/about`, `/products` → frontend |
| 05 | ![Trình duyệt frontend](homework/session_11/exercise_02/05_frontend_browser_access.png) | React render trong Chromium qua Nginx |
| 06 | ![Route API Gateway](homework/session_11/exercise_02/06_api_gateway_routes_verified.png) | `/api/health`, `/api/products`, `/api/request-info` |
| 07 | ![Đường dẫn & query](homework/session_11/exercise_02/07_api_path_query_preserved.png) | `/api/products?id=1` và `POST /api/echo` |
| 08 | ![Header được chuyển tiếp](homework/session_11/exercise_02/08_forwarded_headers_verified.png) | Phase A: XFF bật |
| 09 | ![Không có X-Forwarded-For](homework/session_11/exercise_02/09_without_x_forwarded_for.png) | Phase B: XFF `null`, peer vẫn `127.0.0.1` |
| 10 | ![Header khôi phục](homework/session_11/exercise_02/10_forwarded_headers_restored.png) | Phase C: cấu hình đúng restored |
| 11 | ![Tóm tắt xác minh](homework/session_11/exercise_02/11_routing_verification_summary.png) | `scripts/verify-routing.sh` PASS |

Ảnh bổ sung (không nằm trong 11 ảnh bắt buộc): [API trong trình duyệt](docs/api-browser-access.png).
Bảng SHA-256: [`homework/session_11/exercise_02/screenshots.sha256`](homework/session_11/exercise_02/screenshots.sha256).

## 8. Hướng dẫn tái lập

```bash
export DOCKER_HOST=unix:///run/user/$(id -u)/docker.sock   # rootless Docker
cd md05_ss11_bai_02
cp .env.example .env                                       # PROXY_HOST_PORT=18081
ss -tln | grep ':18081' || echo '18081 free'

docker compose -p rikkei-ss11-bai02 config -q
docker compose -p rikkei-ss11-bai02 up -d --build
docker compose -p rikkei-ss11-bai02 exec -T nginx nginx -t
docker compose -p rikkei-ss11-bai02 exec -T nginx netstat -tlnp

BASE_URL=http://127.0.0.1:18081
curl -i "$BASE_URL/"; curl -i "$BASE_URL/about"; curl -i "$BASE_URL/products"
curl -i "$BASE_URL/api/health"; curl -i "$BASE_URL/api/products?id=1"
curl -sS -H 'Host: ecommerce.test' "$BASE_URL/api/request-info"

bash scripts/verify-routing.sh
bash scripts/header-trap-experiment.sh   # Phase A/B/C, tự khôi phục qua trap

# Dọn dẹp chỉ tài nguyên của bài này:
docker compose -p rikkei-ss11-bai02 down
```

## 9. Tham chiếu triển khai VPS Ubuntu native

`nginx/sites-available/default` là cấu hình mẫu cho Ubuntu VPS (có `listen [::]:80 default_server;` và hai location tương tự):

```bash
sudo cp nginx/sites-available/default /etc/nginx/sites-available/default
sudo ln -sf /etc/nginx/sites-available/default /etc/nginx/sites-enabled/default
sudo nginx -t && sudo systemctl reload nginx
```

Trên VPS native, frontend (`127.0.0.1:3000`) và API Gateway (`127.0.0.1:8080`) là tiến trình/container gắn loopback trên cùng host, nên `127.0.0.1` là peer TCP thực tế. Lưu ý image Docker Nginx đọc `/etc/nginx/conf.d/default.conf`, **không** phải `/etc/nginx/sites-available/default`.
