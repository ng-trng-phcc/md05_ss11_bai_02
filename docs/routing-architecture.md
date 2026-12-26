# Kiến trúc định tuyến đường dẫn — SS11 Bài 02

## 1. Sơ đồ

```text
                       HTTP Client (curl / trình duyệt)
                            |  http://127.0.0.1:18081
                    Host port 18081 (loopback-only)
                            |
                         Nginx (port 80)
                     /             \
             /api/* (prefix dài nhất)  Các đường dẫn khác
                   |                        |
          127.0.0.1:8080              127.0.0.1:3000
                   |                        |
     API Gateway fixture (backend)   React frontend (frontend)

   ┌──────────────────────────────────────────────────────────────┐
   │ Một network namespace dùng chung: network_mode: "service:nginx"│
   └──────────────────────────────────────────────────────────────┘
```

Ba container độc lập của project Compose `rikkei-ss11-bai02`:
`rikkei-ss11-bai02-nginx`, `rikkei-ss11-bai02-frontend`, `rikkei-ss11-bai02-backend`.

## 2. Kiểm chứng cổng lắng nghe thực tế

Lệnh: `docker compose -p rikkei-ss11-bai02 exec -T nginx netstat -tlnp`

```text
tcp  0  0  127.0.0.11:40673  0.0.0.0:*  LISTEN  -                  (DNS resolver của Docker)
tcp  0  0  127.0.0.1:8080    0.0.0.0:*  LISTEN  -                  (backend fixture)
tcp  0  0  0.0.0.0:80        0.0.0.0:*  LISTEN  1/nginx: master pro
tcp  0  0  127.0.0.1:3000    0.0.0.0:*  LISTEN  -                  (frontend React)
```

Host mapping: `127.0.0.1:18081->80/tcp` (chỉ Nginx). Frontend và backend **không** publish cổng ra host. Trên máy vật lý cổng 8080 đang bị tiến trình `gunicorn` khác chiếm dụng, do đó việc giữ backend ở `127.0.0.1:8080` bên trong namespace riêng là bắt buộc để không xung đột với bài khác.

## 3. Cấu hình Nginx đầy đủ (`nginx/default.conf`)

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

Phiên bản triển khai thực tế có thêm chú thích trong file; cấu hình directive hoàn toàn như trên. `127.0.0.1` là địa chỉ IPv4 tường minh của `localhost`, tránh mơ hồ phân giải IPv4/IPv6 trong Alpine.

## 4. Giải thích hai location block

- `location /api/`: prefix dài nhất cho mọi request bắt đầu bằng `/api/`. `proxy_pass http://127.0.0.1:8080;` **không có URI**, nên Nginx chuyển tiếp nguyên vẹn request URI gốc (kể cả `/api/` và query string) tới backend. `proxy_http_version 1.1` và các `proxy_set_header` thiết lập kết nối upstream và lan truyền thông tin client.
- `location /`: prefixcatch-all còn lại, chuyển tiếp tới React frontend trên `127.0.0.1:3000`. Frontend tự xử lý SPA fallback (`index.html`) cho `/`, `/about`, `/products`; **không** chuyển `/api/` về frontend.

### Bảng định tuyến bắt buộc (đã kiểm chứng)

| Request | Upstream | Kết quả nội dung |
|---|---|---|
| `/api/` | `127.0.0.1:8080` | JSON backend (`path: "/api/"`, 404 endpoint) |
| `/api/health` | `127.0.0.1:8080` | `service: "api-gateway"`, `upstream: "rikkei-ss11-bai02-backend"` |
| `/api/products` | `127.0.0.1:8080` | `path: "/api/products"`, danh sách 3 sản phẩm |
| `/api/products?id=1` | `127.0.0.1:8080` | `path: "/api/products"`, `query: {"id": "1"}`, 1 sản phẩm |
| `/api/request-info` | `127.0.0.1:8080` | JSON chẩn đoán lấy từ request thực tế |
| `/` | `127.0.0.1:3000` | HTML React, `frontend-route="/"`, `X-Upstream-App: rikkei-ss11-bai02-frontend` |
| `/about` | `127.0.0.1:3000` | HTML React, `frontend-route="/about"` |
| `/products` | `127.0.0.1:3000` | HTML React, `frontend-route="/products"` |

## 5. Bảo toàn đường dẫn và query string; hành vi dấu `/` cuối của `proxy_pass`

| Cấu hình | URI gửi tới backend cho `/api/products?id=1` |
|---|---|
| `proxy_pass http://127.0.0.1:8080;` (đã dùng) | `/api/products?id=1` — **giữ nguyên `/api/` và query** |
| `proxy_pass http://127.0.0.1:8080/;` (không dùng) | `/products?id=1` — phần `/api/` khớp location bị **thay bằng `/`** |

Phương pháp và phương thức HTTP (`POST /api/echo` với body JSON `{"probe":"ss11-bai02","n":42}`) được chuyển tiếp bình thường; backend trả lại đúng `method: "POST"` và `body.probe: "ss11-bai02"`.

## 6. Biên của `/api`, `/api/`, `/apiXYZ`

- `/api/` → khớp `location /api/` → backend.
- `/api` → Nginx trả **301** tới `/api/` theo cơ chế tự động nối dấu `/` của prefix location có `proxy_pass` (`ngx_http_core_module`). Đây không phải redirect thay cho proxy của `/api/*`;
- `/apiXYZ` → **không** khớp `/api/` (thiếu dấu `/`), rơi vào `location /` → frontend.

Ba trường hợp này **không đồng nhất**, không được mô tả như một phép khớp duy nhất.

## 7. Lựa chọn `$host` và `$http_host`

Cấu hình dùng `proxy_set_header Host $host;` theo yêu cầu. `$host` bỏ port khỏi header Host; `$http_host` giữ nguyên cả `Host` do client gửi kèm port. Trong bài, request kiểm soát gửi `Host: ecommerce.test` → backend nhận đúng `ecommerce.test`. Nếu ứng dụng thực cần bảo toàn cả port (ví dụ `Host: ecommerce.test:18081`), nên dùng `$http_host` (hoặc `map` với fallback `$host` khi rỗng) và đồng thời giới hạn danh sách host được phép để tránh Host header injection.

## 8. Tham chiếu triển khai VPS Ubuntu thực tế

File `nginx/sites-available/default` là bản mẫu cho máy chủ Ubuntu native (có `listen [::]:80 default_server;` và hai location tương tự), sao chép sang `/etc/nginx/sites-available/default`, liên kết symlink tới `/etc/nginx/sites-enabled/default`, sau đó `sudo nginx -t && sudo systemctl reload nginx`. Lưu ý image Docker `nginx:1.30.9-alpine` nạp cấu hình từ `/etc/nginx/conf.d/default.conf`, không phải `/etc/nginx/sites-available/default`.
