# Ghi chú nghiên cứu tài liệu chính thức — SS11 Bài 02

Tài liệu tham khảo đã đọc trực tiếp trong quá trình triển khai:

1. <https://nginx.org/en/docs/http/ngx_http_core_module.html> (chỉ thị `location`, `listen`, biến `$host`, `$http_host`, `$remote_addr`, `$scheme`)
2. <https://nginx.org/en/docs/http/ngx_http_proxy_module.html> (chỉ thị `proxy_pass`, `proxy_set_header`, `proxy_http_version`, `$proxy_add_x_forwarded_for`, `$proxy_host`)
3. <https://docs.nginx.com/nginx/admin-guide/web-server/reverse-proxy/> ( Passing a Request to a Proxied Server / Passing Request Headers)
4. <https://nginx.org/en/docs/http/ngx_http_realip_module.html> (`set_real_ip_from`, `real_ip_header`, `real_ip_recursive`, `$realip_remote_addr`)
5. <https://docs.docker.com/reference/compose-file/services/> (`network_mode`, `ports`, `depends_on`, `container_name`, `volumes`)

## 1. Khớp `location` theo tiền tố (prefix) và tiền tố dài nhất

Theo `ngx_http_core_module`: Nginx trước tiên kiểm tra tất cả `location` dạng chuỗi tiền tố (prefix locations), chọn **tiền tố khớp dài nhất** và ghi nhớ nó. Sau đó mới kiểm tra regex theo thứ tự xuất hiện trong cấu hình, rồi predicate location; nếu không có regex/predicate nào khớp thì dùng prefix đã ghi nhớ. Modifier `^~` dừng việc kiểm tra regex nếu prefix đó là dài nhất; modifier `=` là khớp chính xác và dừng ngay.

Cấu hình của bài chỉ có hai prefix location: `location /api/` (độ dài 5) và `location /` (độ dài 1). Với mọi URI bắt đầu bằng `/api/`, prefix dài nhất là `/api/`, nên đi tới cổng 8080. Mọi URI còn lại khớp `/`, đi tới cổng 3000. Không có regex location nào, nên không có nguy cơ bị regex chặn.

### Hành vi biên: `/api`, `/api/`, `/apiXYZ` — KHÔNG giống nhau

| URI | Hành vi thực tế đã đo được | Giải thích theo tài liệu |
|---|---|---|
| `/api/` | Khớp `location /api/` → `127.0.0.1:8080`, backend trả 404 JSON (`path: "/api/"`) | Tiền tố `/api/` khớp trực tiếp |
| `/api` | Nginx trả **301 Moved Permanently** sang `/api/` | `ngx_http_core_module`: khi location là prefix kết thúc bằng `/` và được xử lý bởi `proxy_pass`, request có URI đúng bằng chuỗi location nhưng thiếu `/` sẽ nhận redirect 301 để nối `/`. Đây là redirect tự động của Nginx, **không** phải redirect thay thế reverse proxy cho `/api/*` |
| `/apiXYZ` | Khớp `location /` → `127.0.0.1:3000`, frontend trả HTML (`frontend-route="/apiXYZ"`) | Không có dấu `/` sau `api`, nên **không** khớp prefix `/api/` |
| `/api/health`, `/api/products`, `/api/products?id=1` | Khớp `location /api/` → backend, `/api/` được giữ nguyên | Prefix dài nhất `/api/` |

Kết luận: `/api`, `/api/` và `/apiXYZ` là ba trường hợp khác nhau; không được khẳng định chúng là một matching duy nhất. Nếu muốn `/api` đi thẳng tới backend mà không qua 301, cần thêm `location = /api { ... }`, nhưng bài yêu cầu **đúng hai primary location blocks** nên giữ nguyên cấu hình hai block theo yêu cầu.

## 2. Ngữ nghĩa `proxy_pass` và dấu gạch chéo cuối

Theo `ngx_http_proxy_module` và hướng dẫn Reverse Proxy của F5/NGINX:

- Nếu `proxy_pass` **có URI** (ví dụ `http://127.0.0.1:8080/`), phần request URI khớp với `location` sẽ bị **thay thế** bằng URI trong `proxy_pass`. Với `location /api/` và `proxy_pass http://127.0.0.1:8080/;`, request `/api/products` bị đổi thành `/products` trước khi gửi tới backend.
- Nếu `proxy_pass` **không có URI** (ví dụ `http://127.0.0.1:8080`), **toàn bộ request URI gốc** (đã chuẩn hóa) được chuyển tiếp nguyên vẹn, bao gồm `/api/` và query string.

Bài này dùng:

```nginx
location /api/ {
    proxy_pass http://127.0.0.1:8080;
}
```

→ `/api/products?id=1` tới backend đúng là `/api/products?id=1` (đã xác thực bằng `/api/request-info` và `/api/products` trả `path: "/api/products"`, `query: {"id": "1"}`). **Không** thêm `/` sau `8080`.

## 3. `proxy_set_header`, `$host` vs `$http_host`, `$remote_addr`, `$proxy_add_x_forwarded_for`

Theo hướng dẫn Reverse Proxy: mặc định Nginx sửa hai header `Host` (= `$proxy_host`) và `Connection` (= `close`), đồng thời bỏ header có giá trị rỗng. Muốn chuyển thông tin client cần dùng `proxy_set_header`.

- `$host`: host từ dòng request Host, **bỏ port**, chữ thường; nếu không có Host thì lấy `server_name`. Khi client gửi `Host: ecommerce.test`, backend nhận `ecommerce.test`.
- `$http_host`: giá trị **nguyên vẹn** của header `Host` do client gửi, **bao gồm cả port** nếu có (ví dụ `ecommerce.test:18081`).
- Lựa chọn của bài: dùng `$host` theo đúng cấu hình mẫu của đề bài. Trong môi trường thử nghiệm (client gửi `Host: ecommerce.test` hoặc `127.0.0.1:18081`), `$host` cho `ecommerce.test` / `127.0.0.1`, đúng yêu cầu xác minh header. Nếu ứng dụng thực cần giữ nguyên cả port do client-supplied `Host` (ví dụ sinh absolute URL/redirect có đúng port ngoài), nên đánh giá `$http_host` với fallback an toàn: `proxy_set_header Host $http_host;` (có thể dùng `map` để rơi về `$host` khi `$http_host` rỗng). Cần lưu ý `$http_host` do client điều khiển, không nên tin cậy khi chặn host không hợp lệ; nên cấu hình `server_name` hoặc danh sách host cho phép.
- `$remote_addr`: địa chỉ IP của **peer TCP trực tiếp** tới Nginx (không phải IP công khai của client khi có NAT/load balancer/port-forward). Trong lab rootless Docker, `127.0.0.1:18081` trên host được chuyển tiếp qua bridge, nên log truy cập của Nginx ghi `$remote_addr = 172.19.0.1` (địa chỉ gateway bridge của tiến trình port-forward), **không** phải `127.0.0.1` của máy vật lý và cũng không phải `127.0.0.1` của kết nối Nginx→backend.
- `$proxy_add_x_forwarded_for`: nối `$remote_addr` vào chuỗi `X-Forwarded-For` hiện có (nếu có, cách nhau bằng `, `); nếu chưa có thì kết quả chính là `$remote_addr`. Chỉ thị này **không xác thực** các entry do client tự gửi. Thử nghiệm thực tế: gửi `X-Forwarded-For: 203.0.113.7` → backend nhận `"203.0.113.7, 172.19.0.1"`.

## 4. Ranh giới tin cậy reverse proxy

`ngx_http_realip_module` nhấn mạnh `set_real_ip_from` chỉ định **địa chỉ được tin cậy** được phép thay thế địa chỉ client; `real_ip_recursive on` chọn địa chỉ không tin cậy cuối cùng trong chuỗi; `$realip_remote_addr` giữ lại địa chỉ gốc. Nguyên tắc áp dụng cho backend:

- Chỉ tin `X-Forwarded-For` / `X-Real-IP` khi kết nối tới tới từ **proxy đã được xác định rõ** (trong lab: `127.0.0.1` trong cùng network namespace, hoặc dải IP cụ thể nếu tách namespace).
- Không để backend tin arbitrary client-supplied forwarded headers; không cấu hình `set_real_ip_from 0.0.0.0/0`.
- `X-Forwarded-For` là thông tin **application-level**, không làm thay đổi TCP peer (`req.socket.remoteAddress` của backend luôn là `127.0.0.1`).

## 5. Docker Compose `network_mode: "service:nginx"`

Theo tài liệu Compose Services: frontend và backend dùng `network_mode: "service:nginx"` để **chia sẻ network namespace** của service `nginx`. Nhờ đó:
- Nginx lắng nghe `0.0.0.0:80` trong namespace dùng chung.
- Frontend lắng nghe `127.0.0.1:3000`, backend lắng nghe `127.0.0.1:8080` trong cùng namespace → Nginx truy cập được qua `localhost`/`127.0.0.1` **mà không cần publish cổng của frontend/backend ra host**.
- Chỉ Nginx có `ports: ["127.0.0.1:${PROXY_HOST_PORT:-18081}:80"]`, tức loopback-only.
- Không dùng `network_mode: host`, không privileged, không mount Docker socket.
- `depends_on: [nginx]` đảm bảo Nginx container được tạo trước; service chia sẻ namespace được Compose khởi tạo sau service chủ.
